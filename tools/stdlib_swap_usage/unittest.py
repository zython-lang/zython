import io
import re
import unittest


class Basic(unittest.TestCase):
    def setUp(self):
        self.data = [1, 2, 3]

    def tearDown(self):
        self.data = None

    def test_equal_ok(self):
        self.assertEqual(sum(self.data), 6)
        self.assertNotEqual(1, 2)
        self.assertTrue(1 < 2)
        self.assertFalse(1 > 2)
        self.assertIn(2, self.data)
        self.assertNotIn(9, self.data)
        self.assertIs(None, None)
        self.assertIsNone(None)
        self.assertIsInstance(3, int)
        self.assertAlmostEqual(0.1 + 0.2, 0.3)
        self.assertGreater(2, 1)
        self.assertLessEqual(1, 1)
        self.assertListEqual([1], [1])
        self.assertDictEqual({"a": 1}, {"a": 1})
        self.assertRegex("hello", "h.l+o")

    def test_equal_fail(self):
        self.assertEqual(1, 2)

    def test_list_fail(self):
        self.assertEqual([1, 2, 3], [1, 2, 4])

    def test_str_fail(self):
        self.assertEqual("abc", "abd")

    def test_true_fail(self):
        self.assertTrue(False, "custom message")

    def test_in_fail(self):
        self.assertIn(5, self.data)

    def test_raises_ok(self):
        with self.assertRaises(ZeroDivisionError):
            1 / 0
        with self.assertRaises(ValueError) as cm:
            int("x")
        self.assertIn("invalid literal", str(cm.exception))
        self.assertRaises(KeyError, lambda: {}["k"])

    def test_raises_fail(self):
        with self.assertRaises(ValueError):
            pass

    def test_error(self):
        raise RuntimeError("boom")

    def test_subtests(self):
        for i in range(4):
            with self.subTest(i=i):
                self.assertNotEqual(i, 2)

    @unittest.skip("not now")
    def test_skipped(self):
        self.fail("never")

    @unittest.skipIf(True, "cond")
    def test_skipped_if(self):
        self.fail("never")

    def test_skip_inside(self):
        self.skipTest("inside")

    @unittest.expectedFailure
    def test_xfail(self):
        self.assertEqual(1, 2)

    @unittest.expectedFailure
    def test_xpass(self):
        self.assertEqual(1, 1)


class Fixtures(unittest.TestCase):
    log = []

    @classmethod
    def setUpClass(cls):
        cls.log.append("setUpClass")

    @classmethod
    def tearDownClass(cls):
        cls.log.append("tearDownClass")

    def test_b(self):
        self.log.append("b")

    def test_a(self):
        self.log.append("a")


def run(cls, verbosity):
    stream = io.StringIO()
    runner = unittest.TextTestRunner(stream=stream, verbosity=verbosity)
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(cls)
    result = runner.run(suite)
    text = re.sub(r"in \d+\.\d+s", "in Ns", stream.getvalue())
    text = re.sub(r'File "[^"]*", line \d+, in \w+', "File F", text)
    text = "\n".join(l for l in text.split("\n") if not l.startswith("    ") and "^" not in l and "~" not in l)
    return result, text


result, text = run(Basic, 0)
print(text)
print(result.testsRun, len(result.failures), len(result.errors), len(result.skipped),
      len(result.expectedFailures), len(result.unexpectedSuccesses), result.wasSuccessful())
result, text = run(Basic, 2)
print("\n".join(sorted(l for l in text.split("\n") if " ... " in l)))
result, text = run(Fixtures, 2)
print(Fixtures.log)
print(result.testsRun, result.wasSuccessful())
print(unittest.TestCase("test_a").id() if False else "id skipped")
