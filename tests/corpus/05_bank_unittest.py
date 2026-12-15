"""A small banking library and its unittest suite, run with a text runner
whose output (without timings) is printed.
"""
import io
import unittest
from decimal import Decimal, ROUND_HALF_UP
from enum import Enum
from functools import total_ordering


class Currency(Enum):
    USD = "USD"
    EUR = "EUR"
    UYU = "UYU"


RATES = {Currency.USD: Decimal("1"), Currency.EUR: Decimal("1.08"), Currency.UYU: Decimal("0.025")}


class BankError(Exception):
    pass


class InsufficientFunds(BankError):
    def __init__(self, needed, available):
        super().__init__(f"needed {needed}, available {available}")
        self.needed = needed
        self.available = available


class AccountClosed(BankError):
    pass


@total_ordering
class Money:
    __slots__ = ("amount", "currency")

    def __init__(self, amount, currency=Currency.USD):
        self.amount = Decimal(str(amount)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        self.currency = currency

    def to(self, currency):
        usd = self.amount * RATES[self.currency]
        return Money(usd / RATES[currency], currency)

    def __add__(self, other):
        if not isinstance(other, Money):
            return NotImplemented
        return Money(self.amount + other.to(self.currency).amount, self.currency)

    def __sub__(self, other):
        return Money(self.amount - other.to(self.currency).amount, self.currency)

    def __neg__(self):
        return Money(-self.amount, self.currency)

    def __eq__(self, other):
        return isinstance(other, Money) and self.to(Currency.USD).amount == other.to(Currency.USD).amount

    def __lt__(self, other):
        return self.to(Currency.USD).amount < other.to(Currency.USD).amount

    def __hash__(self):
        return hash(self.to(Currency.USD).amount)

    def __repr__(self):
        return f"Money({self.amount}, {self.currency.value})"

    def __str__(self):
        return f"{self.amount:,.2f} {self.currency.value}"


class Account:
    _next = 1000

    def __init__(self, owner, currency=Currency.USD, overdraft=0):
        Account._next += 1
        self.number = Account._next
        self.owner = owner
        self.currency = currency
        self._balance = Money(0, currency)
        self.overdraft = Money(overdraft, currency)
        self.history = []
        self.closed = False

    @property
    def balance(self):
        return self._balance

    def _check_open(self):
        if self.closed:
            raise AccountClosed(f"account {self.number} is closed")

    def deposit(self, money):
        self._check_open()
        if money.amount <= 0:
            raise ValueError("deposit must be positive")
        self._balance = self._balance + money
        self.history.append(("deposit", money))
        return self._balance

    def withdraw(self, money):
        self._check_open()
        if money.amount <= 0:
            raise ValueError("withdrawal must be positive")
        available = self._balance + self.overdraft
        if money.to(self.currency) > available:
            raise InsufficientFunds(money, available)
        self._balance = self._balance - money
        self.history.append(("withdraw", money))
        return self._balance

    def close(self):
        if self._balance.amount != 0:
            raise BankError("balance must be zero to close")
        self.closed = True


class Bank:
    def __init__(self):
        self.accounts = {}

    def open(self, owner, currency=Currency.USD, overdraft=0):
        acct = Account(owner, currency, overdraft)
        self.accounts[acct.number] = acct
        return acct

    def transfer(self, src, dst, money):
        a, b = self.accounts[src], self.accounts[dst]
        a.withdraw(money)
        try:
            b.deposit(money)
        except BankError:
            a.deposit(money)
            raise

    def total(self, currency=Currency.USD):
        total = Money(0, currency)
        for acct in self.accounts.values():
            total = total + acct.balance
        return total

    def richest(self):
        return max(self.accounts.values(), key=lambda a: a.balance)


class MoneyTests(unittest.TestCase):
    def test_rounding(self):
        self.assertEqual(Money("1.005").amount, Decimal("1.01"))
        self.assertEqual(Money(2.675).amount, Decimal("2.68"))

    def test_conversion(self):
        cases = [(Currency.EUR, "100", "108.00"), (Currency.UYU, "4000", "100.00"), (Currency.USD, "5", "5.00")]
        for cur, amount, usd in cases:
            with self.subTest(currency=cur.value):
                self.assertEqual(str(Money(amount, cur).to(Currency.USD).amount), usd)

    def test_ordering_and_hash(self):
        a, b = Money(10), Money(10, Currency.EUR)
        self.assertLess(a, b)
        self.assertGreater(b, a)
        self.assertEqual(len({Money(1), Money("1.00"), Money(2)}), 2)
        self.assertEqual(sorted([b, a, Money(1)])[0], Money(1))

    def test_str_repr(self):
        self.assertEqual(str(Money(1234567.5)), "1,234,567.50 USD")
        self.assertEqual(repr(Money(3, Currency.EUR)), "Money(3.00, EUR)")

    def test_add_other_type(self):
        with self.assertRaises(TypeError):
            Money(1) + 5


class AccountTests(unittest.TestCase):
    def setUp(self):
        self.bank = Bank()
        self.alice = self.bank.open("alice", overdraft=50)
        self.bob = self.bank.open("bob", Currency.EUR)

    def test_deposit_withdraw(self):
        self.alice.deposit(Money(100))
        self.alice.withdraw(Money(30))
        self.assertEqual(self.alice.balance, Money(70))
        self.assertEqual([kind for kind, _ in self.alice.history], ["deposit", "withdraw"])

    def test_overdraft(self):
        self.alice.withdraw(Money(40))
        self.assertEqual(self.alice.balance.amount, Decimal("-40.00"))
        with self.assertRaises(InsufficientFunds) as ctx:
            self.alice.withdraw(Money(20))
        self.assertIn("available 10.00 USD", str(ctx.exception))
        self.assertEqual(ctx.exception.needed, Money(20))

    def test_invalid_amounts(self):
        for bad in (0, -5):
            with self.subTest(amount=bad):
                with self.assertRaises(ValueError):
                    self.alice.deposit(Money(bad))

    def test_transfer_converts(self):
        self.alice.deposit(Money(216))
        self.bank.transfer(self.alice.number, self.bob.number, Money(162))
        self.assertEqual(self.bob.balance.amount, Decimal("150.00"))
        self.assertEqual(self.bank.total(), Money(216))
        self.assertIs(self.bank.richest(), self.bob)

    def test_transfer_to_closed_rolls_back(self):
        self.alice.deposit(Money(10))
        self.bob.close()
        with self.assertRaisesRegex(AccountClosed, r"account \d+ is closed"):
            self.bank.transfer(self.alice.number, self.bob.number, Money(5))
        self.assertEqual(self.alice.balance, Money(10))

    def test_close_requires_zero(self):
        self.alice.deposit(Money(1))
        self.assertRaises(BankError, self.alice.close)

    @unittest.skip("statements are not implemented yet")
    def test_statement(self):
        self.fail("unreachable")

    @unittest.expectedFailure
    def test_known_bug(self):
        self.assertEqual(Money("0.1") + Money("0.2"), Money("0.31"))

    def test_this_one_fails(self):
        self.assertEqual(self.alice.owner.title(), "Alicia")


def main():
    suite = unittest.TestSuite()
    loader = unittest.TestLoader()
    suite.addTests(loader.loadTestsFromTestCase(MoneyTests))
    suite.addTests(loader.loadTestsFromTestCase(AccountTests))
    stream = io.StringIO()
    result = unittest.TextTestRunner(stream=stream, verbosity=2).run(suite)
    for line in stream.getvalue().splitlines():
        if line.startswith("Ran ") or line.startswith("  File") or line.startswith("    "):
            continue
        print(line)
    print("tests run:", result.testsRun, "failures:", len(result.failures), "errors:", len(result.errors),
          "skipped:", len(result.skipped), "expected failures:", len(result.expectedFailures))
    print("ok" if result.wasSuccessful() else "not ok")


if __name__ == "__main__":
    main()
