FROM python:3.12-slim
WORKDIR /app
COPY mcp/ /app/mcp/
ENV PYTHONUNBUFFERED=1
ENTRYPOINT ["python3", "/app/mcp/tredfolio_mcp_server.py"]
