# 知新 API 后端镜像。构建：在 server/ 下执行 docker build -t zhixin-api .
FROM golang:1.27 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/zhixin-api ./cmd/zhixin-api

FROM python:3.14-slim
COPY requirements-pdf.txt /requirements-pdf.txt
RUN pip install --no-cache-dir --only-binary=:all: -r /requirements-pdf.txt
COPY --from=build /out/zhixin-api /zhixin-api
EXPOSE 8080
USER 65532:65532
ENTRYPOINT ["/zhixin-api"]
