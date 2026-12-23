# 知新 API 后端镜像。构建：在 server/ 下执行 docker build -t zhixin-api .
FROM golang:1.27@sha256:3e9fdd830830e9c6005d172aefd8a14aa1fd193c9975c6cb244b7810173f6d1a AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd/ ./cmd/
COPY internal/ ./internal/
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/zhixin-api ./cmd/zhixin-api

FROM build AS smoke-build
RUN CGO_ENABLED=0 go test -c -trimpath -o /out/llmproxy.test ./internal/llmproxy

FROM python:3.14-slim@sha256:6d1ef73b35eb9aa9e2e268517bc82e2e8ec7a74dbac397b46c70b020331084d0 AS runtime
ENV PYTHONDONTWRITEBYTECODE=1 \
    ZHIXIN_PDF_PYTHON=/usr/local/bin/python3
COPY requirements-pdf.txt /requirements-pdf.txt
RUN pip install --require-hashes --no-cache-dir --only-binary=:all: -r /requirements-pdf.txt
COPY --from=build /out/zhixin-api /zhixin-api
EXPOSE 8080
USER 65532:65532
ENTRYPOINT ["/zhixin-api"]

# 仅冒烟目标携带测试二进制，默认镜像沿用相同的解释器和非特权用户。
FROM runtime AS smoke
COPY --from=smoke-build /out/llmproxy.test /llmproxy.test

FROM runtime AS production
