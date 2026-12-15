"""unittest: test cases, suites, loaders, results and the text runner.

`TestCase` with the `assert*` methods, `subTest`, `addCleanup`, `skipTest`;
the `skip`, `skipIf`, `skipUnless` and `expectedFailure` decorators;
`TestSuite`, `TestLoader`, `TestResult`, `TextTestResult`,
`TextTestRunner` and `main`, with CPython's report. The compiler registers
every `TestCase` subclass of the program (its test methods, their
docstrings and a skip reason given by a class decorator) with `_register`.
"""

import difflib
import pprint
import sys
import time
import traceback
from typing import Any

__all__ = ["TestResult", "TestCase", "TestSuite", "TextTestRunner", "TestLoader",
           "FunctionTestCase", "main", "defaultTestLoader", "SkipTest", "skip",
           "skipIf", "skipUnless", "expectedFailure", "TextTestResult"]


class SkipTest(Exception):
    """Raise to skip a test (`self.skipTest(reason)`)."""
    pass


class _ExpectedFailure(Exception):
    pass


class _UnexpectedSuccess(Exception):
    pass


# ── Registry of the program's test cases (filled by the compiler) ───────

class _CaseInfo:
    def __init__(self, name, module, cases, tests, docs, setup_class, teardown_class, skip):
        self.name = name
        self.module = module
        self.cases = cases
        self.tests = tests
        self.docs: dict[str, str] = {}
        for k in docs:
            self.docs[str(k)] = str(docs[k])
        self.setup_class = setup_class
        self.teardown_class = teardown_class
        self.skip = skip


_registry: list[_CaseInfo] = []


def _register(name, module, cases, tests, docs, setup_class, teardown_class, skip):
    """One `TestCase` subclass: an instance per test method (`cases`, in the
    order of `tests`), their docstrings, the class fixtures and a skip
    reason (None when it runs)."""
    _registry.append(_CaseInfo(name, module, cases, tests, docs, setup_class, teardown_class, skip))


def _info_for(name):
    for ci in _registry:
        if ci.name == name:
            return ci
    return None


# ── Decorators ──────────────────────────────────────────────────────────

def skip(reason):
    """Unconditionally skip a test."""
    def decorator(test_item):
        def skip_wrapper(*args, **kwargs):
            raise SkipTest(reason)
        return skip_wrapper
    return decorator


def skipIf(condition, reason):
    """Skip a test if the condition is true."""
    def decorator(test_item):
        def skip_wrapper(*args, **kwargs):
            if condition:
                raise SkipTest(reason)
            return test_item(*args, **kwargs)
        return skip_wrapper
    return decorator


def skipUnless(condition, reason):
    """Skip a test unless the condition is true."""
    def decorator(test_item):
        def skip_wrapper(*args, **kwargs):
            if not condition:
                raise SkipTest(reason)
            return test_item(*args, **kwargs)
        return skip_wrapper
    return decorator


def expectedFailure(test_item):
    """The test is expected to fail: a failure is reported as expected and a
    success as unexpected."""
    def wrapper(*args, **kwargs):
        try:
            test_item(*args, **kwargs)
        except SkipTest:
            raise
        except Exception as e:
            raise _ExpectedFailure(type(e).__name__ + ": " + str(e))
        raise _UnexpectedSuccess()
    return wrapper


# ── Messages ─────────────────────────────────────────────────────────────

_MAX_LENGTH = 80


def safe_repr(obj, short=False):
    result = repr(obj)
    if not short or len(result) < _MAX_LENGTH:
        return result
    return result[:_MAX_LENGTH] + ' [truncated]...'




# ── TestCase ─────────────────────────────────────────────────────────────

class _SubTestContext:
    def __init__(self, test, msg, params):
        self.test = test
        self.msg: str | None = msg
        self.params: list[str] = params

    def __enter__(self):
        return None

    def __exit__(self, exc_type, exc, tb):
        if exc is None:
            return False
        desc = self.test._subtest_description(self.msg, self.params)
        if isinstance(exc, SkipTest):
            self.test._sub_results.append(("skip", desc, str(exc)))
        elif isinstance(exc, AssertionError):
            self.test._sub_results.append(("fail", desc, _tb_head(exc) + "AssertionError: " + str(exc) + "\n"))
        else:
            self.test._sub_results.append(("error", desc, _tb_head(exc) + _exc_line(exc) + "\n"))
        return True


def _tb_head(e):
    """`Traceback (most recent call last):` and the frames `e` went
    through, without this module's (the runner's, the assertions'), as
    CPython's unittest shows them."""
    lines = ["Traceback (most recent call last):\n"]
    for f in traceback._frames_of(e):
        if f.filename == __file__:
            continue
        lines.append('  File "%s", line %d, in %s\n' % (f.filename, f.lineno, f.name))
        if f.line:
            lines.append("    " + f.line.strip() + "\n")
    return "".join(lines)


def _exc_line(e):
    s = str(e)
    n = type(e).__name__
    if s == "":
        return n
    return n + ": " + s


class _LogCapture:
    """What `with self.assertLogs(...) as cm:` binds: `cm.records` and
    `cm.output`."""

    def __init__(self):
        self.records = []
        self.output = []


class _AssertLogsContext:
    def __init__(self, test, logger, level, no_logs):
        self.test = test
        self.logger_name = logger
        self.level = level
        self.no_logs = no_logs
        self.cm = _LogCapture()

    def __enter__(self):
        import logging
        if isinstance(self.logger_name, str) or self.logger_name is None:
            self.logger = logging.getLogger(self.logger_name)
        else:
            self.logger = self.logger_name
        lv = self.level
        if lv is None:
            self.lvl = logging.INFO
        elif isinstance(lv, str):
            self.lvl = logging.getLevelName(lv)
        else:
            self.lvl = lv
        self.handler = _CapturingHandler(self.cm)
        self.handler.setLevel(self.lvl)
        self.old_handlers = list(self.logger.handlers)
        self.old_level = self.logger.level
        self.old_propagate = self.logger.propagate
        self.logger.handlers = [self.handler]
        self.logger.setLevel(self.lvl)
        self.logger.propagate = False
        return self.cm

    def __exit__(self, exc_type, exc, tb):
        self.logger.handlers = self.old_handlers
        self.logger.propagate = self.old_propagate
        self.logger.setLevel(self.old_level)
        if exc is not None:
            return False
        if self.no_logs:
            if len(self.cm.records) > 0:
                raise AssertionError("Unexpected logs found: " + repr(self.cm.output))
        elif len(self.cm.records) == 0:
            import logging
            raise AssertionError("no logs of level %s or higher triggered on %s" % (logging.getLevelName(self.lvl), self.logger.name))
        return False


class _CapturingHandler:
    def __init__(self, cm):
        import logging
        self.cm = cm
        self.level = 0
        self.fmt = logging.Formatter("%(levelname)s:%(name)s:%(message)s")

    def setLevel(self, level):
        self.level = level

    def handle(self, record):
        if record.levelno >= self.level:
            self.cm.records.append(record)
            self.cm.output.append(self.fmt.format(record))

    def emit(self, record):
        self.handle(record)


class TestCase:
    """A group of tests: the `test*` methods of a subclass."""

    failureException = AssertionError
    longMessage = True
    maxDiff = 80 * 8

    def __init__(self, methodName="runTest"):
        self._testMethodName = methodName
        self._module = "__main__"
        self._class_name = type(self).__name__
        self._testMethodDoc: str | None = None
        self._cleanups = []
        self._cleanup_args = []
        self._sub_results = []

    def setUp(self):
        pass

    def tearDown(self):
        pass

    @classmethod
    def setUpClass(cls):
        pass

    @classmethod
    def tearDownClass(cls):
        pass

    def _mod(self):
        info = _info_for(self._class_name)
        if info is None:
            return self._module
        return info.module

    def id(self):
        return self._mod() + "." + self._class_name + "." + self._testMethodName

    def __str__(self):
        return "%s (%s.%s.%s)" % (self._testMethodName, self._mod(), self._class_name, self._testMethodName)

    def __repr__(self):
        return "<%s.%s testMethod=%s>" % (self._mod(), self._class_name, self._testMethodName)

    def shortDescription(self):
        doc = self._testMethodDoc
        if doc is None:
            info = _info_for(self._class_name)
            if info is None or self._testMethodName not in info.docs:
                return None
            doc = info.docs[self._testMethodName]
        return doc.strip().split("\n")[0].strip()

    def countTestCases(self):
        return 1

    def defaultTestResult(self):
        return TestResult()

    def addCleanup(self, function, *args):
        self._cleanups.append(function)
        self._cleanup_args.append(list(args))

    def doCleanups(self):
        ok = True
        while self._cleanups:
            function = self._cleanups.pop()
            args = self._cleanup_args.pop()
            try:
                n = len(args)
                if n == 0:
                    function()
                elif n == 1:
                    function(args[0])
                elif n == 2:
                    function(args[0], args[1])
                else:
                    function(args[0], args[1], args[2])
            except Exception:
                ok = False
        return ok

    def subTest(self, msg=None, **params):
        shown = None if msg is None else str(msg)
        return _SubTestContext(self, shown, ["%s=%r" % (k, v) for k, v in params.items()])

    def _subtest_description(self, msg, params):
        parts = []
        if msg is not None:
            parts.append("[" + str(msg) + "]")
        if len(params) > 0:
            parts.append("(" + ", ".join(params) + ")")
        return str(self) + " " + " ".join(parts)

    def _call_test(self):
        getattr(self, self._testMethodName)()

    def run(self, result=None):
        if result is None:
            result = self.defaultTestResult()
        result.startTest(self)
        self._run_body(result)
        result.stopTest(self)
        return result

    def _run_body(self, result):
        info = _info_for(self._class_name)
        if info is not None and info.skip is not None:
            result.addSkip(self, str(info.skip))
            return
        self._sub_results = []
        try:
            self.setUp()
        except SkipTest as e:
            result.addSkip(self, str(e))
            self.doCleanups()
            return
        except Exception as e:
            result.addError(self, _tb_head(e) + _exc_line(e) + "\n")
            self.doCleanups()
            return
        outcome = "ok"
        detail = ""
        try:
            self._call_test()
        except SkipTest as e:
            outcome = "skip"
            detail = str(e)
        except _ExpectedFailure as e:
            outcome = "xfail"
            detail = str(e)
        except _UnexpectedSuccess:
            outcome = "xpass"
        except AssertionError as e:
            outcome = "fail"
            detail = _tb_head(e) + "AssertionError: " + str(e) + "\n"
        except Exception as e:
            outcome = "error"
            detail = _tb_head(e) + _exc_line(e) + "\n"
        try:
            self.tearDown()
        except Exception as e:
            if outcome == "ok":
                outcome = "error"
                detail = _tb_head(e) + _exc_line(e) + "\n"
        self.doCleanups()
        sub_failed = False
        for kind, desc, text in self._sub_results:
            if kind == "skip":
                result.addSubTestSkip(self, desc, text)
            elif kind == "fail":
                result.addSubTestFailure(self, desc, text)
                sub_failed = True
            else:
                result.addSubTestError(self, desc, text)
                sub_failed = True
        if outcome == "ok":
            if not sub_failed:
                result.addSuccess(self)
        elif outcome == "skip":
            result.addSkip(self, detail)
        elif outcome == "xfail":
            result.addExpectedFailure(self, detail)
        elif outcome == "xpass":
            result.addUnexpectedSuccess(self)
        elif outcome == "fail":
            result.addFailure(self, detail)
        else:
            result.addError(self, detail)

    def __call__(self, result=None):
        return self.run(result)

    def debug(self):
        self.setUp()
        self._call_test()
        self.tearDown()
        self.doCleanups()

    # -- assertions -------------------------------------------------------

    def _formatMessage(self, msg, standardMsg):
        if msg is None:
            return standardMsg
        if not self.longMessage:
            return str(msg)
        return standardMsg + " : " + str(msg)

    def fail(self, msg=None):
        raise AssertionError("" if msg is None else str(msg))

    def skipTest(self, reason):
        raise SkipTest(str(reason))

    def _truncate(self, diff):
        if self.maxDiff is None or len(diff) <= self.maxDiff:
            return diff
        return diff[:self.maxDiff] + "\n[diff truncated]"

    def assertEqual(self, first, second, msg=None):
        if first == second:
            return
        if isinstance(first, str) and isinstance(second, str):
            self.assertMultiLineEqual(first, second, msg)
            return
        if isinstance(first, list) and isinstance(second, list):
            self.assertSequenceEqual(first, second, msg, "list")
            return
        if isinstance(first, tuple) and isinstance(second, tuple):
            self.assertSequenceEqual(first, second, msg, "tuple")
            return
        if isinstance(first, dict) and isinstance(second, dict):
            self.assertDictEqual(first, second, msg)
            return
        raise AssertionError(self._formatMessage(msg, "%s != %s" % (safe_repr(first), safe_repr(second))))

    assertEquals = assertEqual

    def assertNotEqual(self, first, second, msg=None):
        if first == second:
            raise AssertionError(self._formatMessage(msg, "%s == %s" % (safe_repr(first), safe_repr(second))))

    def assertTrue(self, expr, msg=None):
        if not expr:
            raise AssertionError(self._formatMessage(msg, "%s is not true" % safe_repr(expr)))

    def assertFalse(self, expr, msg=None):
        if expr:
            raise AssertionError(self._formatMessage(msg, "%s is not false" % safe_repr(expr)))

    def assertIs(self, expr1, expr2, msg=None):
        if expr1 is not expr2:
            raise AssertionError(self._formatMessage(msg, "%s is not %s" % (safe_repr(expr1), safe_repr(expr2))))

    def assertIsNot(self, expr1, expr2, msg=None):
        if expr1 is expr2:
            raise AssertionError(self._formatMessage(msg, "unexpectedly identical: %s" % (safe_repr(expr1),)))

    def assertIsNone(self, obj, msg=None):
        if obj is not None:
            raise AssertionError(self._formatMessage(msg, "%s is not None" % (safe_repr(obj),)))

    def assertIsNotNone(self, obj, msg=None):
        if obj is None:
            raise AssertionError(self._formatMessage(msg, "unexpectedly None"))

    def assertIn(self, member, container, msg=None):
        if member not in container:
            raise AssertionError(self._formatMessage(msg, "%s not found in %s" % (safe_repr(member), safe_repr(container))))

    def assertNotIn(self, member, container, msg=None):
        if member in container:
            raise AssertionError(self._formatMessage(msg, "%s unexpectedly found in %s" % (safe_repr(member), safe_repr(container))))

    def _assert_isinstance(self, ok, obj, cls_repr, msg=None):
        # (`assertIsInstance(obj, C)`: the compiler tests `isinstance` at the
        # call and passes the class's repr.)
        if not ok:
            raise AssertionError(self._formatMessage(msg, "%s is not an instance of %s" % (safe_repr(obj), cls_repr)))

    def _assert_not_isinstance(self, ok, obj, cls_repr, msg=None):
        if ok:
            raise AssertionError(self._formatMessage(msg, "%s is an instance of %s" % (safe_repr(obj), cls_repr)))

    def assertGreater(self, a, b, msg=None):
        if not a > b:
            raise AssertionError(self._formatMessage(msg, "%s not greater than %s" % (safe_repr(a), safe_repr(b))))

    def assertGreaterEqual(self, a, b, msg=None):
        if not a >= b:
            raise AssertionError(self._formatMessage(msg, "%s not greater than or equal to %s" % (safe_repr(a), safe_repr(b))))

    def assertLess(self, a, b, msg=None):
        if not a < b:
            raise AssertionError(self._formatMessage(msg, "%s not less than %s" % (safe_repr(a), safe_repr(b))))

    def assertLessEqual(self, a, b, msg=None):
        if not a <= b:
            raise AssertionError(self._formatMessage(msg, "%s not less than or equal to %s" % (safe_repr(a), safe_repr(b))))

    def assertAlmostEqual(self, first, second, places=None, msg=None, delta=None):
        if first == second:
            return
        if delta is not None and places is not None:
            raise TypeError("specify delta or places not both")
        diff = abs(first - second)
        if delta is not None:
            if diff <= delta:
                return
            standardMsg = "%s != %s within %s delta (%s difference)" % (safe_repr(first), safe_repr(second), safe_repr(delta), safe_repr(diff))
        else:
            if places is None:
                places = 7
            if round(diff, places) == 0:
                return
            standardMsg = "%s != %s within %r places (%s difference)" % (safe_repr(first), safe_repr(second), places, safe_repr(diff))
        raise AssertionError(self._formatMessage(msg, standardMsg))

    def assertNotAlmostEqual(self, first, second, places=None, msg=None, delta=None):
        diff = abs(first - second)
        if delta is not None:
            if not (first == second) and diff > delta:
                return
            standardMsg = "%s == %s within %s delta (%s difference)" % (safe_repr(first), safe_repr(second), safe_repr(delta), safe_repr(diff))
        else:
            if places is None:
                places = 7
            if not (first == second) and round(diff, places) != 0:
                return
            standardMsg = "%s == %s within %r places" % (safe_repr(first), safe_repr(second), places)
        raise AssertionError(self._formatMessage(msg, standardMsg))

    def assertCountEqual(self, first, second, msg=None):
        a = list(first)
        b = list(second)
        missing = []
        extra = list(b)
        diffs = []
        for x in a:
            if x in extra:
                extra.remove(x)
            else:
                missing.append(x)
        if not missing and not extra:
            return
        counted = []
        for x in missing:
            if x not in counted:
                counted.append(x)
                diffs.append("First has %d, Second has %d:  %r" % (a.count(x), b.count(x), x))
        for x in extra:
            if x not in counted:
                counted.append(x)
                diffs.append("First has %d, Second has %d:  %r" % (a.count(x), b.count(x), x))
        standardMsg = "Element counts were not equal:\n" + "\n".join(diffs)
        raise AssertionError(self._formatMessage(msg, standardMsg))

    def assertMultiLineEqual(self, first, second, msg=None):
        if first == second:
            return
        firstlines = first.splitlines(True)
        secondlines = second.splitlines(True)
        if len(firstlines) == 1 and first.strip('\r\n') == first:
            firstlines = [first + '\n']
            secondlines = [second + '\n']
        standardMsg = "%s != %s" % (safe_repr(first, True), safe_repr(second, True))
        diff = '\n' + ''.join(difflib.ndiff(firstlines, secondlines))
        raise AssertionError(self._formatMessage(msg, standardMsg + self._truncate(diff)))

    def assertSequenceEqual(self, seq1, seq2, msg=None, seq_type=None):
        if seq1 == seq2:
            return
        type_name = seq_type if seq_type is not None else "sequence"
        len1 = len(seq1)
        len2 = len(seq2)
        differing = "%ss differ: %s != %s\n" % (type_name.capitalize(), safe_repr(seq1), safe_repr(seq2))
        found = False
        for i in range(min(len1, len2)):
            if seq1[i] != seq2[i]:
                differing += "\nFirst differing element %d:\n%s\n%s\n" % (i, safe_repr(seq1[i]), safe_repr(seq2[i]))
                found = True
                break
        if not found:
            if len1 > len2:
                differing += "\nFirst %s contains %d additional elements.\nFirst extra element %d:\n%s\n" % (type_name, len1 - len2, len2, safe_repr(seq1[len2]))
            elif len1 < len2:
                differing += "\nSecond %s contains %d additional elements.\nFirst extra element %d:\n%s\n" % (type_name, len2 - len1, len1, safe_repr(seq2[len1]))
        diff = "\n" + "\n".join(difflib.ndiff(pprint.pformat(seq1).splitlines(), pprint.pformat(seq2).splitlines()))
        raise AssertionError(self._formatMessage(msg, differing + self._truncate(diff)))

    def assertListEqual(self, list1, list2, msg=None):
        self.assertSequenceEqual(list1, list2, msg, "list")

    def assertTupleEqual(self, tuple1, tuple2, msg=None):
        self.assertSequenceEqual(tuple1, tuple2, msg, "tuple")

    def assertSetEqual(self, set1, set2, msg=None):
        if set1 == set2:
            return
        lines = []
        d1 = [x for x in set1 if x not in set2]
        d2 = [x for x in set2 if x not in set1]
        if d1:
            lines.append("Items in the first set but not the second:")
            for item in d1:
                lines.append(repr(item))
        if d2:
            lines.append("Items in the second set but not the first:")
            for item in d2:
                lines.append(repr(item))
        raise AssertionError(self._formatMessage(msg, "\n".join(lines)))

    def assertDictEqual(self, d1, d2, msg=None):
        if d1 == d2:
            return
        standardMsg = "%s != %s" % (safe_repr(d1, True), safe_repr(d2, True))
        diff = "\n" + "\n".join(difflib.ndiff(pprint.pformat(d1).splitlines(), pprint.pformat(d2).splitlines()))
        raise AssertionError(self._formatMessage(msg, standardMsg + self._truncate(diff)))

    def assertRegex(self, text, expected_regex, msg=None):
        import re
        if re.search(expected_regex, text) is None:
            raise AssertionError(self._formatMessage(msg, "Regex didn't match: %r not found in %r" % (expected_regex, text)))

    def assertNotRegex(self, text, unexpected_regex, msg=None):
        import re
        m = re.search(unexpected_regex, text)
        if m is not None:
            raise AssertionError(self._formatMessage(msg, "Regex matched: %r matches %r in %r" % (text[m.start():m.end()], unexpected_regex, text)))

    def assertLogs(self, logger=None, level=None):
        return _AssertLogsContext(self, logger, level, False)

    def assertNoLogs(self, logger=None, level=None):
        return _AssertLogsContext(self, logger, level, True)


class _RaisesContext:
    """What `with self.assertRaises(E) as cm:` binds: `cm.exception`."""

    def __init__(self, exception):
        self.exception = exception


class FunctionTestCase(TestCase):
    """A test case made from a function."""

    def __init__(self, testFunc, setUp=None, tearDown=None, description=None):
        TestCase.__init__(self, "runTest")
        self._testFunc = testFunc
        self._setUpFunc = setUp
        self._tearDownFunc = tearDown
        self._description = description

    def setUp(self):
        if self._setUpFunc is not None:
            self._setUpFunc()

    def tearDown(self):
        if self._tearDownFunc is not None:
            self._tearDownFunc()

    def _call_test(self):
        self._testFunc()

    def id(self):
        return self._testFunc.__name__

    def __str__(self):
        return "%s (%s)" % ("FunctionTestCase", self._testFunc.__name__)

    def shortDescription(self):
        return self._description


# ── Suites and loading ───────────────────────────────────────────────────

class TestSuite:
    """A collection of tests (cases and suites)."""

    def __init__(self, tests=()):
        self._tests = []
        self.addTests(tests)

    def __iter__(self):
        return iter(self._tests)

    def __repr__(self):
        return "<unittest.suite.TestSuite tests=%r>" % (self._tests,)

    def countTestCases(self):
        n = 0
        for t in self._tests:
            n += t.countTestCases()
        return n

    def addTest(self, test):
        self._tests.append(test)

    def addTests(self, tests):
        for t in tests:
            self.addTest(t)

    def run(self, result, debug=False):
        current = None
        last: Any = None
        for t in self._tests:
            if result.shouldStop:
                break
            if isinstance(t, TestSuite):
                t.run(result)
                continue
            cls = t._class_name
            if cls != current:
                if current is not None:
                    _class_teardown(current, last)
                current = cls
                info = _info_for(cls)
                if info is None or info.skip is None:
                    t.setUpClass()
                last = t
            t.run(result)
        if current is not None:
            _class_teardown(current, last)
        return result

    def __call__(self, result):
        return self.run(result)


def _class_teardown(cls, case):
    info = _info_for(cls)
    if (info is None or info.skip is None) and case is not None:
        case.tearDownClass()


class TestLoader:
    """Builds suites from the program's test cases."""

    testMethodPrefix = "test"
    sortTestMethodsUsing = True

    def __init__(self):
        self.errors = []

    def getTestCaseNames(self, testCaseClass):
        name = _case_name(testCaseClass)
        info = _info_for(name)
        if info is None:
            return []
        names = [n for n in info.tests if n.startswith(self.testMethodPrefix)]
        if self.sortTestMethodsUsing:
            names.sort()
        return names

    def _make(self, info, method):
        return info.cases[info.tests.index(method)]

    def loadTestsFromTestCase(self, testCaseClass):
        name = _case_name(testCaseClass)
        info = _info_for(name)
        suite = TestSuite()
        if info is None:
            return suite
        for m in self.getTestCaseNames(testCaseClass):
            suite.addTest(self._make(info, m))
        return suite

    def loadTestsFromModule(self, module=None, pattern=None):
        suite = TestSuite()
        infos = sorted(_registry, key=lambda ci: ci.name)
        for info in infos:
            names = [n for n in info.tests if n.startswith(self.testMethodPrefix)]
            names.sort()
            inner = TestSuite()
            for m in names:
                inner.addTest(self._make(info, m))
            suite.addTest(inner)
        return suite

    def loadTestsFromName(self, name, module=None):
        parts = name.split(".")
        if parts and parts[0] == "__main__":
            parts = parts[1:]
        suite = TestSuite()
        if not parts:
            return self.loadTestsFromModule(module)
        info = _info_for(parts[0])
        if info is None:
            raise AttributeError("module '__main__' has no attribute '%s'" % parts[0])
        if len(parts) == 1:
            for m in sorted(info.tests):
                suite.addTest(self._make(info, m))
            return suite
        if parts[1] not in info.tests:
            raise AttributeError("type object '%s' has no attribute '%s'" % (parts[0], parts[1]))
        suite.addTest(self._make(info, parts[1]))
        return suite

    def loadTestsFromNames(self, names, module=None):
        return TestSuite([self.loadTestsFromName(n, module) for n in names])


def _case_name(cls):
    return cls.__name__


defaultTestLoader = TestLoader()


def makeSuite(testCaseClass, prefix="test"):
    loader = TestLoader()
    loader.testMethodPrefix = prefix
    return loader.loadTestsFromTestCase(testCaseClass)


# ── Results ──────────────────────────────────────────────────────────────

class TestResult:
    """What a run of tests gives: the failures, errors, skips..."""

    def __init__(self, stream=None, descriptions=None, verbosity=None):
        self.failures = []
        self.errors = []
        self.skipped = []
        self.expectedFailures = []
        self.unexpectedSuccesses = []
        self.testsRun = 0
        self.shouldStop = False
        self.failfast = False
        self.buffer = False

    def startTest(self, test):
        self.testsRun += 1

    def stopTest(self, test):
        pass

    def startTestRun(self):
        pass

    def stopTestRun(self):
        pass

    def addSuccess(self, test):
        pass

    def addError(self, test, err):
        self.errors.append((test, err))
        if self.failfast:
            self.shouldStop = True

    def addFailure(self, test, err):
        self.failures.append((test, err))
        if self.failfast:
            self.shouldStop = True

    def addSubTestFailure(self, test, desc, err):
        self.failures.append((_SubTestRef(desc), err))
        if self.failfast:
            self.shouldStop = True

    def addSubTestError(self, test, desc, err):
        self.errors.append((_SubTestRef(desc), err))
        if self.failfast:
            self.shouldStop = True

    def addSubTestSkip(self, test, desc, reason):
        self.skipped.append((_SubTestRef(desc), reason))

    def addSkip(self, test, reason):
        self.skipped.append((test, reason))

    def addExpectedFailure(self, test, err):
        self.expectedFailures.append((test, err))

    def addUnexpectedSuccess(self, test):
        self.unexpectedSuccesses.append(test)

    def wasSuccessful(self):
        return len(self.failures) == 0 and len(self.errors) == 0 and len(self.unexpectedSuccesses) == 0

    def stop(self):
        self.shouldStop = True

    def __repr__(self):
        return "<unittest.result.TestResult run=%i errors=%i failures=%i>" % (self.testsRun, len(self.errors), len(self.failures))

    def _tr_startTest(self, test):
        self.testsRun += 1
    def _tr_addSuccess(self, test):
        pass
    def _tr_addError(self, test, err):
        self.errors.append((test, err))
        if self.failfast:
            self.shouldStop = True
    def _tr_addFailure(self, test, err):
        self.failures.append((test, err))
        if self.failfast:
            self.shouldStop = True
    def _tr_addSubTestFailure(self, test, desc, err):
        self.failures.append((_SubTestRef(desc), err))
        if self.failfast:
            self.shouldStop = True
    def _tr_addSubTestError(self, test, desc, err):
        self.errors.append((_SubTestRef(desc), err))
        if self.failfast:
            self.shouldStop = True
    def _tr_addSkip(self, test, reason):
        self.skipped.append((test, reason))
    def _tr_addExpectedFailure(self, test, err):
        self.expectedFailures.append((test, err))
    def _tr_addUnexpectedSuccess(self, test):
        self.unexpectedSuccesses.append(test)
    def _tr_init(self):
        self.failures = []
        self.errors = []
        self.skipped = []
        self.expectedFailures = []
        self.unexpectedSuccesses = []
        self.testsRun = 0
        self.shouldStop = False
        self.failfast = False
        self.buffer = False


class _SubTestRef:
    def __init__(self, desc):
        self.desc: str = str(desc)

    def __str__(self):
        return self.desc

    def shortDescription(self):
        return None


class _WritelnDecorator:
    def __init__(self, stream):
        self.stream = stream

    def write(self, s):
        self.stream.write(s)

    def writeln(self, arg=""):
        if arg:
            self.stream.write(arg)
        self.stream.write("\n")

    def flush(self):
        if hasattr(self.stream, "flush"):
            self.stream.flush()


class TextTestResult(TestResult):
    """Prints the progress of a run (dots, or one line per test)."""

    separator1 = "=" * 70
    separator2 = "-" * 70

    def __init__(self, stream, descriptions=True, verbosity=1):
        self._tr_init()
        self.stream = stream
        self.showAll = verbosity > 1
        self.dots = verbosity == 1
        self.descriptions = descriptions
        self._newline = True
        self._last_desc = ""

    def getDescription(self, test):
        doc_first_line = test.shortDescription()
        if self.descriptions and doc_first_line:
            return test.__str__() + "\n" + doc_first_line
        return test.__str__()

    def startTest(self, test):
        self._tr_startTest(test)
        if self.showAll:
            self._last_desc = self.getDescription(test)
            self.stream.write(self._last_desc)
            self.stream.write(" ... ")
            self.stream.flush()
            self._newline = False

    def _status(self, long_text, short):
        if self.showAll:
            if self._newline:
                self.stream.write(self._last_desc)
                self.stream.write(" ... ")
            self.stream.writeln(long_text)
            self._newline = True
        elif self.dots:
            self.stream.write(short)
        self.stream.flush()

    def _sub_status(self, desc, long_text, short):
        if self.showAll:
            if not self._newline:
                self.stream.writeln()
            self.stream.write("  " + desc + " ... ")
            self.stream.writeln(long_text)
            self._newline = True
        elif self.dots:
            self.stream.write(short)
        self.stream.flush()

    def addSuccess(self, test):
        self._tr_addSuccess(test)
        self._status("ok", ".")

    def addError(self, test, err):
        self._tr_addError(test, err)
        self._status("ERROR", "E")

    def addFailure(self, test, err):
        self._tr_addFailure(test, err)
        self._status("FAIL", "F")

    def addSubTestFailure(self, test, desc, err):
        self._tr_addSubTestFailure(test, desc, err)
        self._sub_status(desc, "FAIL", "F")

    def addSubTestError(self, test, desc, err):
        self._tr_addSubTestError(test, desc, err)
        self._sub_status(desc, "ERROR", "E")

    def addSkip(self, test, reason):
        self._tr_addSkip(test, reason)
        self._status("skipped %r" % (reason,), "s")

    def addExpectedFailure(self, test, err):
        self._tr_addExpectedFailure(test, err)
        self._status("expected failure", "x")

    def addUnexpectedSuccess(self, test):
        self._tr_addUnexpectedSuccess(test)
        self._status("unexpected success", "u")

    def printErrors(self):
        if self.dots or self.showAll:
            self.stream.writeln()
            self.stream.flush()
        self.printErrorList("ERROR", self.errors)
        self.printErrorList("FAIL", self.failures)
        for test in self.unexpectedSuccesses:
            self.stream.writeln(self.separator1)
            self.stream.writeln("UNEXPECTED SUCCESS: %s" % (self.getDescription(test),))
        self.stream.flush()

    def printErrorList(self, flavour, errors):
        for test, err in errors:
            self.stream.writeln(self.separator1)
            self.stream.writeln("%s: %s" % (flavour, self.getDescription(test)))
            self.stream.writeln(self.separator2)
            self.stream.writeln("%s" % err)
            self.stream.flush()


class TextTestRunner:
    """Runs a suite and prints its report to `stream` (stderr by default)."""

    def __init__(self, stream=None, descriptions=True, verbosity=1, failfast=False, buffer=False, resultclass=None, warnings=None, tb_locals=False, durations=None):
        if stream is None:
            stream = sys.stderr
        self.stream = _WritelnDecorator(stream)
        self.descriptions = descriptions
        self.verbosity = verbosity
        self.failfast = failfast
        self.buffer = buffer

    def _makeResult(self):
        return TextTestResult(self.stream, self.descriptions, self.verbosity)

    def run(self, test):
        result = self._makeResult()
        result.failfast = self.failfast
        result.buffer = self.buffer
        start = time.perf_counter()
        result.startTestRun()
        test.run(result)
        result.stopTestRun()
        took = time.perf_counter() - start
        result.printErrors()
        self.stream.writeln(result.separator2)
        run = result.testsRun
        self.stream.writeln("Ran %d test%s in %.3fs" % (run, "" if run == 1 else "s", took))
        self.stream.writeln()
        infos = []
        expected_fails = len(result.expectedFailures)
        unexpected = len(result.unexpectedSuccesses)
        skipped = len(result.skipped)
        if not result.wasSuccessful():
            self.stream.write("FAILED")
            failed = len(result.failures)
            errored = len(result.errors)
            if failed:
                infos.append("failures=%d" % failed)
            if errored:
                infos.append("errors=%d" % errored)
        elif run == 0 and not skipped:
            self.stream.write("NO TESTS RAN")
        else:
            self.stream.write("OK")
        if skipped:
            infos.append("skipped=%d" % skipped)
        if expected_fails:
            infos.append("expected failures=%d" % expected_fails)
        if unexpected:
            infos.append("unexpected successes=%d" % unexpected)
        if infos:
            self.stream.writeln(" (%s)" % (", ".join(infos),))
        else:
            self.stream.write("\n")
        self.stream.flush()
        return result


class TestProgram:
    """`unittest.main()`: loads the program's tests, runs them and exits."""

    def __init__(self, module="__main__", defaultTest=None, argv=None, testRunner=None, testLoader=None, exit=True, verbosity=1, failfast=None, catchbreak=None, buffer=None, warnings=None, tb_locals=False, durations=None):
        self.verbosity = verbosity
        self.failfast = bool(failfast)
        self.exit = exit
        args = list(sys.argv[1:]) if argv is None else list(argv[1:])
        names = []
        for a in args:
            if a == "-v" or a == "--verbose":
                self.verbosity = 2
            elif a == "-q" or a == "--quiet":
                self.verbosity = 0
            elif a == "-f" or a == "--failfast":
                self.failfast = True
            elif not a.startswith("-"):
                names.append(a)
        loader = defaultTestLoader if testLoader is None else testLoader
        if names:
            self.test = loader.loadTestsFromNames(names)
        elif defaultTest is not None:
            if isinstance(defaultTest, str):
                self.test = loader.loadTestsFromNames([defaultTest])
            else:
                self.test = loader.loadTestsFromNames(list(defaultTest))
        else:
            self.test = loader.loadTestsFromModule(module)
        if testRunner is None:
            self.result = TextTestRunner(verbosity=self.verbosity, failfast=self.failfast).run(self.test)
        else:
            self.result = testRunner.run(self.test)
        if self.exit:
            sys.exit(0 if self.result.wasSuccessful() else 1)


def main(module="__main__", defaultTest=None, argv=None, testRunner=None, testLoader=None, exit=True, verbosity=1, failfast=None, catchbreak=None, buffer=None, warnings=None):
    """Load the program's tests, run them with the text runner, and exit
    with status 1 if any failed (`exit=False` to return instead)."""
    return TestProgram(module, defaultTest, argv, testRunner, testLoader, exit, verbosity, failfast, catchbreak, buffer, warnings)
