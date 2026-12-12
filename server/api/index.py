"""Vercel entry point for the Cue FastAPI backend.

Vercel's Python runtime serves an ASGI object named ``app`` directly. Do not
add a module-level ``handler``: the runtime then expects a
``BaseHTTPRequestHandler`` subclass and the function fails at start.
"""

import os
import sys

# Put the server root on the path so `app.main` can be imported.
PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if PROJECT_ROOT not in sys.path:
    sys.path.insert(0, PROJECT_ROOT)

from app.main import app  # noqa: E402,F401
