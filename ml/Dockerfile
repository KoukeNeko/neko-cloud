FROM python:3.12-slim
WORKDIR /app
# CPU-only torch keeps the image ~2 GB smaller than the default CUDA build.
RUN pip install --no-cache-dir torch --index-url https://download.pytorch.org/whl/cpu
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY server.py .
ENV NEKO_ML_MODELS=/models NEKO_ML_LISTEN=0.0.0.0:3003
VOLUME /models
EXPOSE 3003
CMD ["python", "server.py"]
