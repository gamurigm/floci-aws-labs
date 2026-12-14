FROM golang:1.27.5-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY main.go .
RUN CGO_ENABLED=0 go build -trimpath -o /orders .

FROM alpine:3.23
COPY --from=build /orders /usr/local/bin/orders
USER 65532:65532
ENTRYPOINT ["/usr/local/bin/orders"]
