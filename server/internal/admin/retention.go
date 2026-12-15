package admin

import (
	"errors"
	"fmt"
	"log/slog"
	"net/http"

	openapi_types "github.com/oapi-codegen/runtime/types"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/retention"
)

// RetentionAdmin 承载 GET /admin/v1/retention 留存视图处理器。
type RetentionAdmin struct {
	reporter *retention.Reporter
	log      *slog.Logger
}

func NewRetentionAdmin(reporter *retention.Reporter, log *slog.Logger) *RetentionAdmin {
	return &RetentionAdmin{reporter: reporter, log: log}
}

func (a *RetentionAdmin) Report(w http.ResponseWriter, r *http.Request, params api.GetAdminV1RetentionParams) {
	days := retention.ReportDefaultDays
	if params.Days != nil {
		days = *params.Days
	}
	report, err := a.reporter.Report(r.Context(), days)
	switch {
	case errors.Is(err, retention.ErrInvalidRange):
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
			fmt.Sprintf("days: 1 to %d", retention.ReportMaxDays))
		return
	case err != nil:
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	out := api.AdminRetentionReport{
		Timezone: report.Timezone,
		Days:     report.Days,
		Daily:    make([]api.AdminRetentionDay, 0, len(report.Daily)),
		Cohorts:  make([]api.AdminRetentionCohort, 0, len(report.Cohorts)),
	}
	for _, day := range report.Daily {
		out.Daily = append(out.Daily, api.AdminRetentionDay{
			Day: openapi_types.Date{Time: day.Day}, Installs: day.Installs, Users: day.Users,
		})
	}
	for _, cohort := range report.Cohorts {
		out.Cohorts = append(out.Cohorts, api.AdminRetentionCohort{
			FirstDay: openapi_types.Date{Time: cohort.FirstDay}, Installs: cohort.Installs,
			Returned7d: cohort.Returned7d, Returned28d: cohort.Returned28d,
		})
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}
