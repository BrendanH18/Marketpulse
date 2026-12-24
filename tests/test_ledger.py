import pytest

from marketpulse.ledger import CashFlow, contribution_room, replay, replay_by_day, tfsa_limit
from marketpulse.models import Account, AccountType, Transaction, TxnType

ACCOUNTS = {
    1: Account(name="Main", id=1, currency="CAD"),
    2: Account(name="TFSA", id=2, type=AccountType.TFSA, currency="CAD", track_cash=True),
}


def txn(kind, day, symbol="", qty=0.0, price=0.0, amount=0.0, fees=0.0, account=1, ccy="CAD", **kw):
    return Transaction(
        account_id=account,
        type=kind,
        date=day,
        symbol=symbol,
        quantity=qty,
        price=price,
        amount=amount,
        fees=fees,
        currency=ccy,
        **kw,
    )


@pytest.mark.parametrize(
    ("moved", "bought", "first", "since"),
    [
        (10, None, "2024-03-01", "2024-01-01"),  # all of it
        (4, None, "2024-03-01", "2024-01-01"),  # part of it
        (10, "2024-02-01", "2024-02-01", "2024-01-01"),  # to some bought later than it
        (10, "2023-02-01", "2023-02-01", "2023-02-01"),  # and earlier
    ],
)
def test_a_transfer_starts_the_accrual_over_but_not_how_long_it_was_held(moved, bought, first, since):
    entries = [txn(TxnType.BUY, "2024-01-01", "A", 10, 10)]
    if bought:
        entries.append(txn(TxnType.BUY, bought, "A", 3, 10, account=2))
    entries.append(txn(TxnType.TRANSFER, "2024-03-01", "A", moved, target_account_id=2))
    state = replay(entries, ACCOUNTS)
    assert (state.holdings[2, "A"].first_date, state.holdings[2, "A"].held_since) == (first, since)
    # Sold and bought again, it's held since the second purchase.
    entries += [txn(TxnType.SELL, "2024-04-01", "A", 13, 10, account=2)]
    entries += [txn(TxnType.BUY, "2024-05-01", "A", 1, 10, account=2)]
    assert replay(entries, ACCOUNTS).holdings[2, "A"].held_since == "2024-05-01"


def test_buys_blend_average_cost_including_fees():
    s = replay(
        [txn(TxnType.BUY, "2024-01-01", "A", 10, 30, fees=5), txn(TxnType.BUY, "2024-02-01", "A", 10, 40)], ACCOUNTS
    )
    h = s.holdings[(1, "A")]
    assert h.quantity == 20
    assert h.book == pytest.approx(705)
    assert h.avg_cost == pytest.approx(35.25)
    assert h.first_date == "2024-01-01"


def test_sell_realizes_gain_at_average_cost():
    s = replay(
        [
            txn(TxnType.BUY, "2024-01-01", "A", 10, 30),
            txn(TxnType.BUY, "2024-01-02", "A", 10, 40),
            txn(TxnType.SELL, "2024-03-01", "A", 5, 50, fees=5),
        ],
        ACCOUNTS,
    )
    sale = s.realized[0]
    assert sale.cost == pytest.approx(175)
    assert sale.proceeds == pytest.approx(245)
    assert sale.gain == pytest.approx(70)
    assert s.holdings[(1, "A")].quantity == 15
    assert s.holdings[(1, "A")].avg_cost == pytest.approx(35)


def test_backdated_buy_replays_in_date_order():
    s = replay(
        [
            txn(TxnType.BUY, "2024-03-01", "A", 10, 20, id=1),
            txn(TxnType.SELL, "2024-03-02", "A", 10, 25, id=2),
            txn(TxnType.BUY, "2024-01-01", "A", 10, 10, id=3),
        ],
        ACCOUNTS,
    )
    # 20 shares averaging 15 when the sale happens
    assert s.realized[0].gain == pytest.approx(100)
    assert s.holdings[(1, "A")].quantity == 10


def test_oversell_is_reported_and_clamped():
    s = replay(
        [txn(TxnType.BUY, "2024-01-01", "A", 5, 10, id=1), txn(TxnType.SELL, "2024-01-02", "A", 10, 12, id=2)], ACCOUNTS
    )
    assert len(s.issues) == 1 and s.issues[0].txn_id == 2
    assert s.realized[0].quantity == 5
    assert not s.open_holdings()


def test_sell_with_nothing_held_is_an_issue():
    s = replay([txn(TxnType.SELL, "2024-01-02", "A", 1, 12)], ACCOUNTS)
    assert s.issues and not s.realized


def test_same_day_deposit_funds_buy_in_cash_account():
    s = replay(
        [
            txn(TxnType.BUY, "2024-01-02", "VFV.TO", 10, 100, account=2, id=1),
            txn(TxnType.DEPOSIT, "2024-01-02", amount=1000, account=2, id=2),
        ],
        ACCOUNTS,
    )
    assert s.cash[(2, "CAD")] == pytest.approx(0)
    assert s.flows[0].amount == 1000


def test_split_keeps_cost_base():
    s = replay([txn(TxnType.BUY, "2024-01-01", "A", 10, 100), txn(TxnType.SPLIT, "2024-06-01", "A", ratio=4)], ACCOUNTS)
    h = s.holdings[(1, "A")]
    assert h.quantity == 40 and h.book == pytest.approx(1000) and h.avg_cost == pytest.approx(25)
    assert s.issues == []


def test_split_with_nothing_held_is_an_issue():
    # Before the buy, and in an account that never held it: both do nothing, and both are flagged.
    s = replay(
        [
            txn(TxnType.SPLIT, "2024-01-01", "A", ratio=2, id=1),
            txn(TxnType.BUY, "2024-02-01", "A", 10, 100, id=2),
            txn(TxnType.SPLIT, "2024-06-01", "A", ratio=2, account=2, id=3),
        ],
        ACCOUNTS,
    )
    assert s.holdings[(1, "A")].quantity == 10
    assert [(i.txn_id, i.message) for i in s.issues] == [
        (1, "Split of A with nothing held"),
        (3, "Split of A with nothing held"),
    ]


def test_return_of_capital_reduces_acb_and_excess_is_gain():
    s = replay(
        [
            txn(TxnType.BUY, "2024-01-01", "A", 1, 10),
            txn(TxnType.ROC, "2024-02-01", "A", amount=4),
            txn(TxnType.ROC, "2024-03-01", "A", amount=10),
        ],
        ACCOUNTS,
    )
    assert s.holdings[(1, "A")].book == 0
    assert s.realized[-1].gain == pytest.approx(4)


def test_transfer_moves_cost_base_between_accounts():
    s = replay(
        [txn(TxnType.BUY, "2024-01-01", "A", 10, 10), txn(TxnType.TRANSFER, "2024-02-01", "A", 4, target_account_id=2)],
        ACCOUNTS,
    )
    assert (s.holdings[(1, "A")].quantity, s.holdings[(1, "A")].book) == (6, pytest.approx(60))
    assert (s.holdings[(2, "A")].quantity, s.holdings[(2, "A")].book) == (4, pytest.approx(40))
    assert not s.realized
    assert not s.issues


def test_a_transfer_of_more_than_is_held_moves_what_is_held_and_is_flagged():
    s = replay(
        [txn(TxnType.BUY, "2024-01-01", "A", 5, 10), txn(TxnType.TRANSFER, "2024-02-01", "A", 8, target_account_id=2)],
        ACCOUNTS,
    )
    assert (s.holdings[(1, "A")].quantity, s.holdings[(2, "A")].quantity) == (0, 5)  # unchanged: the held 5 move
    assert [i.message for i in s.issues] == ["Transfer of 8.0000 A exceeds 5.0000 held"]


def test_drip_adds_shares_and_income():
    s = replay([txn(TxnType.DRIP, "2024-01-01", "A", 2, 50)], ACCOUNTS)
    assert s.holdings[(1, "A")].quantity == 2
    assert s.income[0].amount == pytest.approx(100)


def test_cash_is_tracked_only_for_cash_accounts():
    s = replay(
        [
            txn(TxnType.DIVIDEND, "2024-01-01", "A", amount=10, account=1),
            txn(TxnType.DIVIDEND, "2024-01-01", "A", amount=7, account=2),
            txn(TxnType.FEE, "2024-01-02", amount=2, account=2),
        ],
        ACCOUNTS,
    )
    assert s.cash_balances() == {(2, "CAD"): pytest.approx(5)}
    assert sum(i.amount for i in s.income) == 17


def test_valuation_marks_manual_assets_and_until_filter():
    txns = [
        txn(TxnType.BUY, "2020-01-01", "HOUSE", 1, 500_000),
        txn(TxnType.VALUATION, "2024-01-01", "HOUSE", price=650_000),
    ]
    assert replay(txns, ACCOUNTS).valuations["HOUSE"] == ("2024-01-01", 650_000)
    assert "HOUSE" not in replay(txns, ACCOUNTS, until="2023-12-31").valuations


def test_tfsa_room_rolls_forward_with_limits_and_withdrawals():
    flows = [CashFlow("2025-03-01", 2, 5000, "CAD"), CashFlow("2025-06-01", 2, -2000, "CAD")]
    next_year = contribution_room("TFSA", 2025, 10000, flows, {2}, current_year=2026)
    assert next_year.new_limits == 7000
    assert next_year.withdrawals_added_back == 2000
    assert next_year.remaining == pytest.approx(14000)
    same_year = contribution_room("TFSA", 2025, 10000, flows, {2}, current_year=2025)
    assert same_year.remaining == pytest.approx(5000)


def test_rrsp_room_only_subtracts_contributions():
    flows = [CashFlow("2026-02-01", 5, 3000, "CAD"), CashFlow("2026-02-01", 9, 999, "CAD")]
    assert contribution_room("RRSP", 2026, 20000, flows, {5}, current_year=2027).remaining == pytest.approx(17000)


def test_tfsa_limits():
    assert tfsa_limit(2015) == 10000
    assert tfsa_limit(2008) == 0
    assert tfsa_limit(2027) == 7500
    assert tfsa_limit(2031) == 7500  # later years reuse the last published limit


def _adds_up(status):
    """RoomStatus's columns must always reconcile to `remaining`."""
    return status.remaining == pytest.approx(
        status.starting_room
        + status.new_limits
        + status.withdrawals_added_back
        - status.contributions
        - status.forfeited
    )


def test_fhsa_carry_forward_is_capped_at_one_year_of_room():
    # Opened 2023 with $8,000 and never used. 2024: $8,000 + $8,000 carried = $16,000.
    # 2025 and 2026: still $16,000, as the extra $8,000 each year is forfeited, not banked.
    s = contribution_room("FHSA", 2023, 8000, [], {7}, current_year=2026)
    assert s.remaining == pytest.approx(16000)  # MarketPulse 2.0 said $32,000
    assert s.new_limits == 24000 and s.forfeited == pytest.approx(16000)
    assert _adds_up(s)


def test_fhsa_room_after_regular_contributions():
    flows = [CashFlow("2023-06-01", 7, 8000, "CAD"), CashFlow("2024-06-01", 7, 5000, "CAD")]
    s = contribution_room("FHSA", 2023, 8000, flows, {7}, current_year=2025)
    # 2024: $8,000 new, $3,000 unused → 2025: $8,000 + $3,000 = $11,000.
    assert s.remaining == pytest.approx(11000) and s.forfeited == 0 and _adds_up(s)


def test_fhsa_over_contribution_eats_into_next_years_room():
    flows = [CashFlow("2025-03-01", 7, 10000, "CAD")]
    s = contribution_room("FHSA", 2025, 8000, flows, {7}, current_year=2026)
    assert s.remaining == pytest.approx(6000) and _adds_up(s)
    same_year = contribution_room("FHSA", 2025, 8000, flows, {7}, current_year=2025)
    assert same_year.remaining == pytest.approx(-2000)  # over-contributed right now


def test_fhsa_lifetime_limit_caps_annual_room():
    # $28,000 already in over 2023–2025, so only $12,000 of the $40,000 is left,
    # even though CRA's notice says $16,000 of annual room for 2026.
    flows = [
        CashFlow("2023-06-01", 7, 8000, "CAD"),
        CashFlow("2024-06-01", 7, 8000, "CAD"),
        CashFlow("2025-06-01", 7, 12000, "CAD"),
    ]
    s = contribution_room("FHSA", 2026, 16000, flows, {7}, current_year=2026)
    assert s.remaining == pytest.approx(12000) and s.forfeited == pytest.approx(4000)
    assert s.contributions == 0 and _adds_up(s)  # only 2026 onward counts as "this period"


def test_tfsa_and_rrsp_statuses_also_reconcile():
    flows = [CashFlow("2025-03-01", 2, 5000, "CAD"), CashFlow("2025-06-01", 2, -2000, "CAD")]
    assert _adds_up(contribution_room("TFSA", 2025, 10000, flows, {2}, current_year=2026))
    assert _adds_up(contribution_room("RRSP", 2025, 10000, flows, {2}, current_year=2026))


def test_dust_sell_of_a_position_never_opened_is_ignored():
    # Used to raise AttributeError (the missing holding was dereferenced).
    s = replay([txn(TxnType.SELL, "2024-01-01", "A", 1e-10, 10)], ACCOUNTS)
    assert not s.realized


def test_replay_by_day_matches_replay_until():
    txns = [
        txn(TxnType.BUY, "2023-12-20", "A", 10, 100, id=1),  # before start: applied on day one
        txn(TxnType.DEPOSIT, "2024-01-02", amount=500, account=2, id=2),
        txn(TxnType.BUY, "2024-01-02", "B", 5, 100, account=2, id=3),  # same day as the deposit
        txn(TxnType.SELL, "2024-01-04", "A", 4, 120, id=4),
        txn(TxnType.VALUATION, "2024-01-05", "H", price=99, id=5),
        txn(TxnType.BUY, "2024-01-09", "C", 1, 1, id=6),  # after end: never applied
    ]

    def fingerprint(state):
        return (
            {k: (round(h.quantity, 9), round(h.book, 6)) for k, h in state.holdings.items()},
            dict(state.cash),
            dict(state.valuations),
            len(state.flows),
            len(state.realized),
        )

    days = [iso for iso, _ in replay_by_day(txns, ACCOUNTS, "2024-01-01", "2024-01-06")]
    assert days == [f"2024-01-0{d}" for d in range(1, 7)]
    for iso, state in replay_by_day(txns, ACCOUNTS, "2024-01-01", "2024-01-06"):
        assert fingerprint(state) == fingerprint(replay(txns, ACCOUNTS, until=iso)), iso
    final = list(replay_by_day(txns, ACCOUNTS, "2024-01-01", "2024-01-06"))[-1][1]
    assert (1, "C") not in final.holdings
