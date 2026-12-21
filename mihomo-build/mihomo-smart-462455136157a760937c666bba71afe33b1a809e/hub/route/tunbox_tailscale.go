package route

import (
	"context"
	"net"
	"time"

	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
	"github.com/metacubex/mihomo/tunnel"
)

type tunboxTailnetReader interface {
	TunboxTailnetStatus(context.Context) (any, error)
}

func getTunboxTailnetStatus(w http.ResponseWriter, r *http.Request) {
	const outbound = "__tunbox_tailscale"
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil || !net.ParseIP(host).IsLoopback() {
		http.Error(w, "local controller only", http.StatusForbidden)
		return
	}
	proxy := tunnel.ConfiguredProxy(outbound)
	if proxy == nil || tunnel.Mode() != tunnel.Rule {
		http.NotFound(w, r)
		return
	}
	reader, ok := proxy.Adapter().(tunboxTailnetReader)
	if !ok {
		http.NotFound(w, r)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 4*time.Second)
	defer cancel()
	status, err := reader.TunboxTailnetStatus(ctx)
	if err != nil || proxy != tunnel.ConfiguredProxy(outbound) || tunnel.Mode() != tunnel.Rule {
		http.Error(w, "Tailscale status unavailable", http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	render.JSON(w, r, status)
}
