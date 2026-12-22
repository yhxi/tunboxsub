package route

import (
	"context"
	"strings"
	"testing"

	"github.com/metacubex/http/httptest"
	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

type wrappedTailnetFixture struct {
	outbound.ProxyAdapter
}

func (*wrappedTailnetFixture) TunboxTailnetStatus(context.Context) (any, error) {
	return map[string]any{"state": "running", "devices": []map[string]any{
		{"name": "nas", "ips": []string{"100.64.1.2"}, "online": true},
	}}, nil
}

func TestTunboxTailnetStatusThroughLifecycleWrapper(t *testing.T) {
	proxy := &wrappedTailnetFixture{ProxyAdapter: outbound.NewDirect()}
	wrapped := outbound.NewAutoCloseProxyAdapter(proxy)
	defer wrapped.Close()
	previousMode, previousProxies, previousProviders := tunnel.Mode(), tunnel.Proxies(), tunnel.Providers()
	t.Cleanup(func() {
		tunnel.UpdateProxies(previousProxies, previousProviders)
		tunnel.SetMode(previousMode)
	})
	tunnel.UpdateProxies(map[string]C.Proxy{"__tunbox_tailscale": adapter.NewProxy(wrapped)}, nil)
	tunnel.SetMode(tunnel.Rule)

	req := httptest.NewRequest("GET", "/tunbox/tailscale/status", nil)
	req.RemoteAddr = "127.0.0.1:51000"
	req.Header.Set("Authorization", "Bearer fixture")
	rec := httptest.NewRecorder()
	router(false, "fixture", "", Cors{}).ServeHTTP(rec, req)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "\"name\":\"nas\"") ||
		!strings.Contains(rec.Body.String(), "\"online\":true") || rec.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("wrapped peer status got HTTP %d: %s", rec.Code, rec.Body.String())
	}

	req.Header.Del("Authorization")
	rec = httptest.NewRecorder()
	router(false, "fixture", "", Cors{}).ServeHTTP(rec, req)
	if rec.Code != 401 {
		t.Fatalf("unauthenticated status got HTTP %d", rec.Code)
	}
}
