# Container images for the whole platform (see docker-compose.yml and the "Docker" section of README.md).
#
#   target app  -> Python: the FastAPI API (uvicorn) and the screener worker, same image, different command
#   target web  -> nginx: the built frontend plus the reverse proxy to the API (rate limits, security headers)
#
#   docker compose build            # builds both

# ---------- frontend build ----------
FROM node:22-alpine AS web-build
WORKDIR /src/web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY web/ ./
RUN npm run build

# ---------- API + screener ----------
FROM python:3.12-slim AS app
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    MALLOC_ARENA_MAX=2
# Unprivileged runtime user; /data is the one writable place (users database + screener state and data cache).
RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid app --home-dir /nonexistent --shell /usr/sbin/nologin app \
 && mkdir -p /data/screener && chown -R app:app /data && chmod 700 /data
WORKDIR /opt/backtest-platform
COPY engine/ engine/
COPY api/requirements.txt api/requirements.txt
# tzdata: the screener worker schedules its daily run in Asia/Jakarta.
RUN pip install ./engine -r api/requirements.txt tzdata
COPY api/ api/
WORKDIR /opt/backtest-platform/api
ENV BT_AUTH_DB=/data/auth.db \
    BT_SCREENER_DIR=/data/screener \
    BT_SCREENER_RUNNER=external
USER app
VOLUME ["/data"]
EXPOSE 8001
# The API port is only reachable inside the compose network (the web container is the public entry point), so
# forwarded headers are trusted from any peer there; nginx overwrites X-Forwarded-For with the real client IP.
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8001", "--workers", "1", \
     "--proxy-headers", "--forwarded-allow-ips", "*", "--no-server-header"]

# ---------- static files + reverse proxy ----------
FROM nginx:1.27-alpine AS web
COPY deploy/docker/nginx.conf /etc/nginx/conf.d/default.conf
COPY deploy/docker/proxy.inc /etc/nginx/conf.d/proxy.inc
COPY --from=web-build /src/web/dist /usr/share/nginx/html
EXPOSE 8080
