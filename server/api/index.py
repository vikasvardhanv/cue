"""Vercel serverless handler for the Cue FastAPI backend.

Mangum adapts the ASGI FastAPI app to Vercel's serverless function format.
"""

from mangum import Mangum
from app.main import app

handler = Mangum(app, lifespan="off")
