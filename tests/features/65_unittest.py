# unittest: assertions and their messages, failures, errors, skips,
# expected failures, subTest, cleanups, fixtures, loader, suite, runner.
import io
import re
import unittest

log = []


def clean(text):
    out = []
    for line in text.split("\n"):
        if line.startswith("  File ") or line.startswith("    ") or line.startswith("  ~") or line.strip().startswith("^"):
            continue
        out.append(re.sub(r"in \d+\.\d+s", "in X.XXXs", line))
    return "\n".join(out)


class Basic(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        log.append("setUpClass")

    @classmethod
    def tearDownClass(cls):
        log.append("tearDownClass")

    def setUp(self):
        self.items = [1, 2, 3]

    def tearDown(self):
        log.append("tearDown")

    def test_equal(self):
        """Equal things are equal."""
        self.assertEqual(sum(self.items), 6)
        self.assertNotEqual(1, 2)
        self.assertTrue(self.items)
        self.assertFalse([])
        self.assertIn(2, self.items)
        self.assertNotIn(9, self.items)
        self.assertIsNone(None)
        self.assertIsNotNone(0)
        self.assertIsInstance(3, int)
        self.assertGreater(3, 2)
        self.assertLessEqual(2, 2)
        self.assertAlmostEqual(0.1 + 0.2, 0.3)
        self.assertAlmostEqual(1.0, 1.05, delta=0.1)
        self.assertCountEqual([1, 2, 2], [2, 1, 2])
        self.assertRegex("hello world", r"wor.d")
        self.assertListEqual([1, 2], [1, 2])
        self.assertDictEqual({"a": 1}, {"a": 1})

    def test_raises(self):
        with self.assertRaises(ZeroDivisionError):
            1 / 0
        with self.assertRaises(KeyError) as cm:
            {}["k"]
        self.assertEqual(str(cm.exception), "'k'")
        self.assertRaises(ValueError, int, "x")

    def test_fail_equal(self):
        self.assertEqual(1, 2)

    def test_fail_message(self):
        self.assertTrue(False, "custom message")

    def test_fail_str(self):
        self.assertEqual("abc", "abd")

    def test_error(self):
        raise ValueError("boom")

    def test_skip(self):
        self.skipTest("not today")

    @unittest.skip("decorated skip")
    def test_skip_decorated(self):
        pass

    @unittest.skipIf(True, "condition")
    def test_skip_if(self):
        pass

    @unittest.skipUnless(True, "never")
    def test_skip_unless_runs(self):
        pass

    @unittest.expectedFailure
    def test_expected_failure(self):
        self.assertEqual(1, 0)

    @unittest.expectedFailure
    def test_unexpected_success(self):
        pass

    def test_subtests(self):
        for i in range(4):
            with self.subTest(i=i):
                self.assertEqual(i % 2, 0)

    def test_cleanup(self):
        self.addCleanup(log.append, "cleanup")
        self.assertTrue(True)


@unittest.skip("whole class")
class Skipped(unittest.TestCase):
    def test_a(self):
        pass


class Other(unittest.TestCase):
    def test_one(self):
        self.assertEqual([1, 2], [1, 2])

    def test_two(self):
        self.assertSequenceEqual((1, 2), (1, 2))


loader = unittest.TestLoader()
print(loader.getTestCaseNames(Basic))
suite = loader.loadTestsFromTestCase(Basic)
print(suite.countTestCases())
for v in (1, 2):
    stream = io.StringIO()
    result = unittest.TextTestRunner(stream=stream, verbosity=v).run(loader.loadTestsFromTestCase(Basic))
    print(clean(stream.getvalue()))
    print(result.testsRun, len(result.failures), len(result.errors), len(result.skipped),
          len(result.expectedFailures), len(result.unexpectedSuccesses), result.wasSuccessful())
print(log[:3], log.count("cleanup"), log.count("tearDownClass"))

stream = io.StringIO()
r = unittest.TextTestRunner(stream=stream).run(loader.loadTestsFromTestCase(Other))
print(clean(stream.getvalue()), r.wasSuccessful())
stream = io.StringIO()
r = unittest.TextTestRunner(stream=stream).run(loader.loadTestsFromTestCase(Skipped))
print(clean(stream.getvalue()), len(r.skipped))
s2 = unittest.TestSuite()
s2.addTest(Other("test_two"))
s2.addTests([Other("test_one")])
stream = io.StringIO()
r = unittest.TextTestRunner(stream=stream, verbosity=2).run(s2)
print(clean(stream.getvalue()))
t = Other("test_one")
print(t.id(), str(t), repr(t), t.countTestCases())
res = unittest.TestResult()
t.run(res)
print(res.testsRun, res.wasSuccessful())
stream = io.StringIO()
r = unittest.TextTestRunner(stream=stream, failfast=True).run(loader.loadTestsFromTestCase(Basic))
print(r.testsRun < 15, r.shouldStop)
stream = io.StringIO()
prog = unittest.main(argv=["prog", "Other"], exit=False, testRunner=unittest.TextTestRunner(stream=stream))
print(prog.result.testsRun, prog.result.wasSuccessful(), clean(stream.getvalue()))
