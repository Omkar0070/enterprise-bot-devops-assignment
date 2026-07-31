# ── Stage 1: build ───────────────────────────────────────────────
FROM python:3.12.8-slim AS builder

WORKDIR /build
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

# ── Stage 2: runtime ─────────────────────────────────────────────
FROM python:3.12.8-slim

# Create a non-root user with explicit numeric UID 1000
RUN groupadd -g 1000 appuser && useradd -u 1000 -g 1000 -r -d /app -s /sbin/nologin appuser

WORKDIR /app

# Copy installed packages from builder
COPY --from=builder /install /usr/local

# Copy application code
COPY app.py .

# Switch to non-root user by UID
USER 1000:1000

EXPOSE 8080

# Use gunicorn for production; bind to 0.0.0.0:8080
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--workers", "2", "--access-logfile", "-", "app:app"]
