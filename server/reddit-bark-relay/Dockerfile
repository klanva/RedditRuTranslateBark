FROM python:3.12-slim

WORKDIR /app
COPY relay.py /app/relay.py

ENV PYTHONUNBUFFERED=1
ENV STATE_FILE=/data/state.json

VOLUME ["/data"]
CMD ["python3", "/app/relay.py"]
