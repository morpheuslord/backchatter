"""Answers like Ollama, with the small scripted model from the tests. For the end-to-end run only."""

import sys
from http.server import ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "backend"))
from tests.test_ai import Fake

ThreadingHTTPServer(("0.0.0.0", 11500), Fake).serve_forever()
