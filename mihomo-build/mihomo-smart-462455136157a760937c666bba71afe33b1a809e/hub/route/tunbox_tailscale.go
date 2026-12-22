package route

import (
	"context"
	"net"
	"time"

	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/tunnel"
)

func getTunboxTailnetStatus(w http.ResponseWriter, r *http.Request) {
	const outboundName = "__tunbox_tailscale"
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil || !net.ParseIP(host).IsLoopback() {
		http.Error(w, "local controller only", http.StatusForbidden)
		return
	}
	proxy := tunnel.ConfiguredProxy(outboundName)
	if proxy == nil || tunnel.Mode() != tunnel.Rule {
		http.NotFound(w, r)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 4*time.Second)
	defer cancel()
	status, supported, err := outbound.ReadTunboxTailnetStatus(ctx, proxy.Adapter())
	if !supported {
		http.NotFound(w, r)
		return
	}
	if err != nil || proxy != tunnel.ConfiguredProxy(outboundName) || tunnel.Mode() != tunnel.Rule {
		http.Error(w, "Tailscale status unavailable", http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	render.JSON(w, r, status)
}
