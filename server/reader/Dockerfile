# Talks to a USB NFC reader (PC/SC). It needs root inside the container for the USB device, and reaches only Redis.
# Alpine, because Debian leaves many known problems in its base unfixed.
FROM python:3.13-alpine
RUN apk upgrade --no-cache && apk add --no-cache pcsc-lite ccid \
 && apk add --no-cache --virtual build gcc musl-dev swig pcsc-lite-dev \
 && pip install --no-cache-dir pyscard==2.3.2 redis==8.2.1 \
 && python -m pip uninstall -qy pip \
 && apk del build \
 && pcscd --disable-polkit --version && python -c "import smartcard.System"
COPY reader.py start.sh /app/
CMD ["sh", "/app/start.sh"]
