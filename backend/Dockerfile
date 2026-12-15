FROM python:3.13-slim AS dependencies
COPY --from=ghcr.io/astral-sh/uv:0.11.14 /uv /usr/local/bin/uv
WORKDIR /app
COPY pyproject.toml uv.lock ./
RUN uv sync --locked --no-dev --no-install-project --no-cache

FROM python:3.13-slim
ENV PATH="/app/.venv/bin:$PATH" PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 TOODLE_DB=/data/toodle.db
WORKDIR /app
RUN groupadd -g 10001 toodle && useradd --no-create-home -u 10001 -g 10001 toodle \
    && install -d -m 0700 -o 10001 -g 10001 /data
COPY --from=dependencies /app/.venv /app/.venv
COPY toodle/ ./toodle/
VOLUME ["/data"]
EXPOSE 8765
USER 10001:10001
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
  CMD ["python", "-c", "from urllib.request import urlopen; urlopen('http://127.0.0.1:8765/health', timeout=3).close()"]
CMD ["uvicorn", "toodle.main:create_app", "--factory", "--host", "0.0.0.0", "--port", "8765", "--no-access-log"]
