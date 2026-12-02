# The Verdict bridge for the airline domain, for Cloud Run (verdict_bridge/README.md, "Deploying").
# Only tau2's code, the airline data and the bridge go in; the rest of the repo is not needed.
FROM python:3.12-slim
COPY --from=ghcr.io/astral-sh/uv:0.12.3 /uv /bin/uv

RUN useradd -m -u 1000 app
WORKDIR /app
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy PYTHONUNBUFFERED=1

COPY pyproject.toml uv.lock README.md ./
COPY src ./src
RUN uv sync --frozen --no-dev \
 && uv pip install opentelemetry-sdk opentelemetry-exporter-otlp-proto-http
COPY data/tau2/domains/airline ./data/tau2/domains/airline
COPY verdict_bridge ./verdict_bridge

RUN chown -R app /app
USER app
EXPOSE 8080
ENV PORT=8080
CMD [".venv/bin/python", "verdict_bridge/verdict_bridge.py"]
