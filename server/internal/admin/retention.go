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
		Timezone:       report.Timezone,
		Days:           report.Days,
		Daily:          make([]api.AdminRetentionDay, 0, len(report.Daily)),
		Cohorts:        make([]api.AdminRetentionCohort, 0, len(report.Cohorts)),
		Versions:       make([]api.AdminRetentionValue, 0, len(report.Versions)),
		Platforms:      make([]api.AdminRetentionValue, 0, len(report.Platforms)),
		Features:       featureUsageDTO(report.Features),
		FeatureWindows: make([]api.AdminFeatureWindow, 0, len(report.FeatureWindows)),
		FeatureDaily:   make([]api.AdminFeatureDay, 0, len(report.FeatureDaily)),
		ActiveWindows: api.AdminActiveWindows{
			Devices7d: report.Windows.Devices7d, Devices28d: report.Windows.Devices28d,
			Installs7d: report.Windows.Installs7d, Installs28d: report.Windows.Installs28d,
			Users7d: report.Windows.Users7d, Users28d: report.Windows.Users28d,
		},
	}
	for _, day := range report.Daily {
		out.Daily = append(out.Daily, api.AdminRetentionDay{
			Day:     openapi_types.Date{Time: day.Day},
			Devices: day.Devices, Installs: day.Installs, Users: day.Users,
		})
	}
	for _, cohort := range report.Cohorts {
		out.Cohorts = append(out.Cohorts, api.AdminRetentionCohort{
			FirstDay: openapi_types.Date{Time: cohort.FirstDay}, Installs: cohort.Installs,
			Returned7d: cohort.Returned7d, Returned28d: cohort.Returned28d,
		})
	}
	for _, value := range report.Versions {
		out.Versions = append(out.Versions, api.AdminRetentionValue{Label: value.Label, Installs: value.Installs})
	}
	for _, value := range report.Platforms {
		out.Platforms = append(out.Platforms, api.AdminRetentionValue{Label: value.Label, Installs: value.Installs})
	}
	for _, window := range report.FeatureWindows {
		out.FeatureWindows = append(out.FeatureWindows, api.AdminFeatureWindow{
			Days: api.AdminFeatureWindowDays(window.Days), Features: featureUsageDTO(window.Features),
		})
	}
	for _, day := range report.FeatureDaily {
		item := api.AdminFeatureDay{
			Day: openapi_types.Date{Time: day.Day}, ActiveInstalls: day.ActiveInstalls,
			Features: make([]api.AdminFeatureDayUse, 0, len(day.Features)),
		}
		for _, value := range day.Features {
			item.Features = append(item.Features, api.AdminFeatureDayUse{Feature: value.Feature, UsedInstalls: value.Installs})
		}
		out.FeatureDaily = append(out.FeatureDaily, item)
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}

func featureUsageDTO(rows []retention.FeatureUsage) []api.AdminFeatureUsage {
	out := make([]api.AdminFeatureUsage, 0, len(rows))
	for _, row := range rows {
		out = append(out, api.AdminFeatureUsage{
			Feature: row.Feature, UsedInstalls: row.UsedInstalls, ActiveInstalls: row.ActiveInstalls,
		})
	}
	return out
}
