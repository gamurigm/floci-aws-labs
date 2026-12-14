package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/service/s3"
	s3types "github.com/aws/aws-sdk-go-v2/service/s3/types"
	"github.com/aws/aws-sdk-go-v2/service/sqs"
	"github.com/coreos/go-oidc/v3/oidc"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

const maxOrderSize = 4096

type order struct {
	ID   string `json:"id"`
	Item string `json:"item"`
}

type cloud struct {
	bucket, queue string
	s3            *s3.Client
	sqs           *sqs.Client
}

func required(name string) string {
	value := os.Getenv(name)
	if value == "" {
		slog.Error("missing configuration", "name", name)
		os.Exit(1)
	}
	return value
}

func main() {
	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stdout, nil)))
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	if len(os.Args) != 2 || (os.Args[1] != "api" && os.Args[1] != "worker") {
		slog.Error("specify api or worker")
		os.Exit(1)
	}
	endpoint := required("AWS_ENDPOINT_URL")
	cfg, err := config.LoadDefaultConfig(ctx, config.WithRegion("us-east-1"))
	if err != nil {
		slog.Error("AWS SDK configuration", "error", err)
		os.Exit(1)
	}
	c := cloud{
		bucket: required("ORDERS_BUCKET"), queue: required("ORDERS_QUEUE_URL"),
		s3: s3.NewFromConfig(cfg, func(o *s3.Options) {
			o.UsePathStyle, o.BaseEndpoint = true, &endpoint
		}),
		sqs: sqs.NewFromConfig(cfg, func(o *sqs.Options) { o.BaseEndpoint = &endpoint }),
	}
	if os.Args[1] == "worker" {
		c.work(ctx)
		return
	}
	jwks := oidc.NewRemoteKeySet(oidc.ClientContext(ctx, &http.Client{Timeout: 5 * time.Second}), required("OIDC_JWKS_URL"))
	verifier := oidc.NewVerifier(required("OIDC_ISSUER"), jwks, &oidc.Config{ClientID: "orders-api"})
	server := &http.Server{Addr: ":8080", Handler: c.routes(verifier), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 15 * time.Second}
	go func() {
		<-ctx.Done()
		drain, stop := context.WithTimeout(context.Background(), 10*time.Second)
		defer stop()
		_ = server.Shutdown(drain)
	}()
	if err := server.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		slog.Error("api listener", "error", err)
		os.Exit(1)
	}
}

func (c cloud) routes(verifier *oidc.IDTokenVerifier) http.Handler {
	mux := http.NewServeMux()
	registry := prometheus.NewRegistry()
	duration := prometheus.NewHistogramVec(prometheus.HistogramOpts{
		Name: "orders_http_request_duration_seconds",
		Help: "Duration of orders API requests, including authentication.",
	}, []string{"method", "code"})
	registry.MustRegister(duration)

	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})
	mux.Handle("GET /metrics", promhttp.HandlerFor(registry, promhttp.HandlerOpts{}))
	mux.Handle("POST /orders", promhttp.InstrumentHandlerDuration(duration, authorize(verifier, "orders:write", c.create)))
	mux.Handle("GET /orders/{id}", promhttp.InstrumentHandlerDuration(duration, authorize(verifier, "orders:read", c.read)))
	return mux
}

func authorize(verifier *oidc.IDTokenVerifier, role string, next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		raw, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok || raw == "" {
			slog.Info("authorization", "action", role, "decision", "unauthenticated")
			http.Error(w, "authentication required", http.StatusUnauthorized)
			return
		}
		token, err := verifier.Verify(r.Context(), raw)
		var claims struct {
			Type   string `json:"typ"`
			Access map[string]struct {
				Roles []string `json:"roles"`
			} `json:"resource_access"`
		}
		if err != nil || token.Claims(&claims) != nil || claims.Type != "Bearer" || token.Subject == "" {
			slog.Info("authorization", "action", role, "decision", "invalid_token")
			http.Error(w, "invalid access token", http.StatusUnauthorized)
			return
		}
		for _, granted := range claims.Access["orders-api"].Roles {
			if granted == role {
				slog.Info("authorization", "subject", token.Subject, "action", role, "decision", "allow")
				next(w, r)
				return
			}
		}
		slog.Info("authorization", "subject", token.Subject, "action", role, "decision", "deny")
		http.Error(w, "forbidden", http.StatusForbidden)
	}
}

func (c cloud) create(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Item string `json:"item"`
	}
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxOrderSize))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&input) != nil || decoder.Decode(new(any)) != io.EOF || strings.TrimSpace(input.Item) == "" {
		http.Error(w, "expected an item", http.StatusBadRequest)
		return
	}
	var id [16]byte
	rand.Read(id[:])
	entry := order{ID: hex.EncodeToString(id[:]), Item: input.Item}
	payload, _ := json.Marshal(entry)
	body := string(payload)
	if _, err := c.sqs.SendMessage(r.Context(), &sqs.SendMessageInput{QueueUrl: &c.queue, MessageBody: &body}); err != nil {
		slog.Error("send order", "order_id", entry.ID, "error", err)
		http.Error(w, "queue unavailable", http.StatusServiceUnavailable)
		return
	}
	slog.Info("order queued", "order_id", entry.ID)
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Location", "/orders/"+entry.ID)
	w.WriteHeader(http.StatusAccepted)
	_ = json.NewEncoder(w).Encode(map[string]string{"id": entry.ID})
}

func validID(id string) bool {
	_, err := hex.DecodeString(id)
	return len(id) == 32 && err == nil
}

func (c cloud) read(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validID(id) {
		http.Error(w, "invalid order ID", http.StatusBadRequest)
		return
	}
	key := "orders/" + id + ".json"
	out, err := c.s3.GetObject(r.Context(), &s3.GetObjectInput{Bucket: &c.bucket, Key: &key})
	if err != nil {
		var missing *s3types.NoSuchKey
		if errors.As(err, &missing) {
			http.Error(w, "order not available", http.StatusNotFound)
			return
		}
		slog.Error("get order", "order_id", id, "error", err)
		http.Error(w, "storage unavailable", http.StatusServiceUnavailable)
		return
	}
	defer out.Body.Close()
	w.Header().Set("Content-Type", "application/json")
	_, _ = io.Copy(w, out.Body)
}

func (c cloud) work(ctx context.Context) {
	for ctx.Err() == nil {
		out, err := c.sqs.ReceiveMessage(ctx, &sqs.ReceiveMessageInput{QueueUrl: &c.queue, MaxNumberOfMessages: 1, WaitTimeSeconds: 10})
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			slog.Error("receive order", "error", err)
			select {
			case <-ctx.Done():
			case <-time.After(2 * time.Second):
			}
			continue
		}
		for _, message := range out.Messages {
			if message.Body == nil || message.ReceiptHandle == nil {
				continue
			}
			if err := c.process(ctx, *message.Body); err != nil {
				slog.Warn("order left for retry", "message_id", message.MessageId, "error", err)
				continue
			}
			if _, err := c.sqs.DeleteMessage(ctx, &sqs.DeleteMessageInput{QueueUrl: &c.queue, ReceiptHandle: message.ReceiptHandle}); err != nil {
				slog.Warn("acknowledge order", "message_id", message.MessageId, "error", err)
			}
		}
	}
}

func (c cloud) process(ctx context.Context, raw string) error {
	var entry order
	if json.Unmarshal([]byte(raw), &entry) != nil || !validID(entry.ID) || strings.TrimSpace(entry.Item) == "" {
		return fmt.Errorf("invalid order")
	}
	key := "orders/" + entry.ID + ".json"
	payload, _ := json.Marshal(entry)
	contentType := "application/json"
	_, err := c.s3.PutObject(ctx, &s3.PutObjectInput{
		Bucket: &c.bucket, Key: &key, Body: bytes.NewReader(payload), ContentType: &contentType,
	})
	if err == nil {
		slog.Info("order processed", "order_id", entry.ID)
	}
	return err
}
