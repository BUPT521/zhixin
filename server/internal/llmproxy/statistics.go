package llmproxy

import (
	"context"
	"net/http"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type ReportFilter struct {
	From, To, Purpose, Gate, Workload string
	Summary                           bool
}

type StatisticsStore interface {
	TariffStore
	ModelStatistics(context.Context, ReportFilter) (map[string]any, error)
}

func (a *Admin) Statistics(w http.ResponseWriter, r *http.Request, params api.GetAdminV1StatisticsParams) {
	store, ok := a.proxy.quota.(StatisticsStore)
	if !ok {
		httpx.WriteProblem(w, r, 503, httpx.CodeUnavailable, "statistics unavailable")
		return
	}
	days := httpx.Deref(params.Days, 7)
	f := ReportFilter{
		Purpose:  httpx.Deref(params.Purpose, ""),
		Gate:     httpx.Deref(params.Gate, ""),
		Workload: httpx.Deref(params.Workload, ""),
		Summary:  httpx.Deref(params.Summary, false),
	}
	if days < 1 || days > 90 || (f.Gate != "" && f.Gate != "app" && f.Gate != "key") || (f.Workload != "" && f.Workload != "foreground" && f.Workload != "background") || (f.Purpose != "" && !identifier.MatchString(f.Purpose)) {
		httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "invalid report filter")
		return
	}
	end := a.proxy.dayTime()
	f.From = end.AddDate(0, 0, 1-days).Format("2006-01-02")
	f.To = end.Format("2006-01-02")
	report, err := store.ModelStatistics(r.Context(), f)
	if err != nil {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	if !f.Summary {
		prices, err := store.CurrentTariff(r.Context())
		if err != nil {
			httpx.WriteInternal(w, r, a.proxy.log, err)
			return
		}
		report["prices"] = prices
	}
	report["from_day"] = f.From
	report["to_day"] = f.To
	httpx.WriteJSON(w, 200, report)
}
