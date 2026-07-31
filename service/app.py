"""Lightweight HTTP service for the Enterprise Bot DevOps take-home."""

import os
import socket

from flask import Flask, jsonify

app = Flask(__name__)


@app.route("/")
def index():
    """Return app metadata as JSON. APP_NAME and VERSION come from env vars."""
    return jsonify(
        app=os.environ.get("APP_NAME", "unknown"),
        version=os.environ.get("VERSION", "0.0.0"),
        pod=socket.gethostname(),
    )


@app.route("/healthz")
def healthz():
    """Simple liveness / readiness probe endpoint."""
    return jsonify(status="ok"), 200


if __name__ == "__main__":
    port = int(os.environ.get("PORT", 8080))
    app.run(host="0.0.0.0", port=port)
