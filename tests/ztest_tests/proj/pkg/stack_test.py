import unittest
class T(unittest.TestCase):
    def test_push(self):
        self.assertEqual([1] + [2], [1, 2])
if __name__ == "__main__":
    unittest.main()
