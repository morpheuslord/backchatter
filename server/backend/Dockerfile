# One image for api, ingest, worker, ai and egress. The compose file picks the command.
# age/go.mod pins age and what it's made of: its own release holds an older cryptography package with known problems.
FROM golang:1.27-alpine AS age
ENV CGO_ENABLED=0
WORKDIR /src
COPY age/go.mod age/go.sum ./
RUN go build -trimpath -ldflags="-s -w" -o /go/bin/ filippo.io/age/cmd/age filippo.io/age/cmd/age-keygen

# pg_dump must not be older than the database. These come from the same release as the database image.
FROM postgres:18-alpine AS pg
RUN apk upgrade --no-cache && mkdir -p /out/bin /out/lib && cd /usr/local/bin && cp pg_dump pg_restore psql /out/bin/ \
 && for x in pg_dump pg_restore psql; do ldd $x; done | awk '/=> \//{print $3}' | sort -u | grep -v musl | xargs -I{} cp -L {} /out/lib/

FROM python:3.13-alpine AS build
RUN pip install --no-cache-dir uv==0.11.32
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy UV_PYTHON_DOWNLOADS=never UV_PROJECT_ENVIRONMENT=/app
WORKDIR /src
COPY pyproject.toml uv.lock ./
RUN uv sync --locked --no-dev --no-install-project
COPY backchatter ./backchatter
RUN uv sync --locked --no-dev --no-editable

# Alpine, because Debian leaves many known problems in its base unfixed. coreutils: restore.sh of 1.0.0 needs its sha256sum.
FROM python:3.13-alpine
COPY --from=age /go/bin/age /go/bin/age-keygen /usr/local/bin/
COPY --from=pg /out /opt/pg
RUN apk upgrade --no-cache && apk add --no-cache coreutils && python -m pip uninstall -qy pip \
 && for x in pg_dump pg_restore psql; do printf '#!/bin/sh\nLD_LIBRARY_PATH=/opt/pg/lib exec /opt/pg/bin/%s "$@"\n' $x > /usr/local/bin/$x; chmod 755 /usr/local/bin/$x; done \
 && adduser -D -H -u 10001 -s /sbin/nologin backchatter \
 && install -d -o backchatter -g backchatter -m 700 /data /keys /ai-keys /backups
COPY --from=build /app /app
ENV PATH=/app/bin:$PATH PYTHONUNBUFFERED=1 DATA_DIR=/data KEYS_DIR=/keys AI_KEYS_DIR=/ai-keys BACKUPS_DIR=/backups
USER backchatter
EXPOSE 8000
CMD ["uvicorn", "backchatter.api:app", "--host", "0.0.0.0", "--port", "8000", "--no-server-header"]
