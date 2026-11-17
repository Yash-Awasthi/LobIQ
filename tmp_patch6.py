"""Add a MissingBash test class to studio/test_studio.py."""
import io

P = "/work/studio/test_studio.py"
s = io.open(P, encoding="utf-8").read()

anchor = "\n\nclass Server(unittest.TestCase):\n"
assert anchor in s

block = '''


class MissingBash(unittest.TestCase):
    """scripts/lobiq is a bash script. Without a shell the studio used to die inside subprocess with a
    FileNotFoundError, which reads as a studio bug; it now says which shell is missing."""

    def setUp(self):
        self.real = server.BASH
        server.BASH = "/nonexistent/bash-for-this-test"

    def tearDown(self):
        server.BASH = self.real

    def test_the_problem_is_named_not_raised(self):
        problem = server.bash_problem()
        self.assertIsNotNone(problem)
        self.assertIn("/nonexistent/bash-for-this-test", problem)

    def test_a_run_is_refused_with_the_reason(self):
        code, body = call("/api/jobs", {"kind": "demo"})
        self.assertEqual(code, 503)
        self.assertIn("/nonexistent/bash-for-this-test", body["error"])

    def test_a_working_shell_reports_nothing(self):
        server.BASH = self.real
        self.assertIsNone(server.bash_problem())


class Server(unittest.TestCase):
'''

s = s.replace(anchor, block, 1)
io.open(P, "w", encoding="utf-8", newline="\n").write(s)
print("tests added")
