package pg

import (
	"context"
	"errors"
	"fmt"
	"math"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

var (
	_ nowpay.Ledger        = (*Store)(nil)
	_ nowpay.PurchaseStore = (*Store)(nil)
	_ nowpay.BalanceStore  = (*Store)(nil)
)

// CheckNowPaySchema 核对购买入口、核销流水、结算待办与余额副本，核对通过后才启用余额写入。
func (s *Store) CheckNowPaySchema(ctx context.Context) error {
	var installed, balance, purchaseColumns, purchaseIndex, chargePending, chargeColumns, chargeStatus bool
	err := s.pool.QueryRow(ctx, `SELECT
		to_regclass('nowpay_charge') IS NOT NULL AND to_regclass('nowpay_purchase') IS NOT NULL,
		to_regclass('nowpay_balance') IS NOT NULL,
		(SELECT count(*) FROM information_schema.columns
		  WHERE table_schema = current_schema() AND table_name = 'nowpay_purchase'
		    AND column_name IN ('client_request_no', 'state', 'updated_at')) = 3,
		to_regclass('nowpay_purchase_client_request_idx') IS NOT NULL,
		to_regclass('llm_charge_pending') IS NOT NULL,
		(SELECT count(*) FROM information_schema.columns
		  WHERE table_schema = current_schema() AND table_name = 'nowpay_charge'
		    AND column_name IN ('claimed_at', 'attempts', 'last_attempt_at')) = 3,
		(SELECT count(*) FROM pg_constraint
		  WHERE conrelid = to_regclass('nowpay_charge') AND contype = 'c'
		    AND pg_get_constraintdef(oid) LIKE '%abandoned%') > 0`).
		Scan(&installed, &balance, &purchaseColumns, &purchaseIndex, &chargePending,
			&chargeColumns, &chargeStatus)
	if err != nil {
		return err
	}
	if !installed {
		return errors.New("pg: 即刻收收款需要按 schema.sql 建好 nowpay_charge 与 nowpay_purchase")
	}
	if !balance {
		return errors.New("pg: 缺少 nowpay_balance 表")
	}
	if !purchaseColumns || !purchaseIndex {
		return errors.New("pg: nowpay_purchase 缺 client_request_no、state、updated_at 或幂等键索引")
	}
	// 结算事务会写这张待办，缺表时每一次结算都会失败，所以启动时直接拒绝（ADR-0087）。
	if !chargePending {
		return errors.New("pg: 缺少 llm_charge_pending 表")
	}
	// 认领、尝试计数与轮转时刻是发送与补查的必经步骤，缺列时每一笔核销都发不出去
	// （ADR-0088、ADR-0089）。
	if !chargeColumns {
		return errors.New("pg: nowpay_charge 缺 claimed_at、attempts 或 last_attempt_at 列")
	}
	// 状态约束不包含 abandoned 时，补查到上限的流水落不成终态，积压会重新变成死循环。
	if !chargeStatus {
		return errors.New("pg: nowpay_charge 的 status 检查约束还没有包含 abandoned")
	}
	s.balanceReady.Store(true)
	return nil
}

// SaveBalance 用即刻收报告的剩余积分覆盖本地余额副本（ADR-0069）。asOf 是这份余额
// 对应的快照时刻：查询响应带 as_of_time 时用它，核销结果没有携带时用发起核销的时刻。
// 副本只用于判断能不能放行，真正的余额在支付宝一侧；晚到的旧快照不会覆盖新副本
// （ADR-0073）。账号已经删除时外键拒绝写入，按错误返回。只有开启收款并通过启动
// 检查之后才写入副本。
func (s *Store) SaveBalance(ctx context.Context, userID string, remaining int64, asOf time.Time) error {
	if userID == "" || !s.balanceReady.Load() {
		return nil
	}
	syncedAt, err := pgTime(asOf)
	if err != nil {
		return err
	}
	return s.q.SaveBalance(ctx, db.SaveBalanceParams{
		UserID: userID, RemainingPoints: remaining, SyncedAt: syncedAt,
	})
}

// PointCharges 返回账号最近的核销流水，供管理后台查看。没有开通收款时返回空；
// 只读，不改变流水状态。删号之后解除关联的行不再属于任何账号，不返回。
func (s *Store) PointCharges(ctx context.Context, userID string, limit int) ([]llmproxy.PointCharge, error) {
	if s.nowpay == nil || limit < 1 {
		return nil, nil
	}
	rows, err := s.q.RecentChargesByUser(ctx, db.RecentChargesByUserParams{
		UserID: text(userID), MaxRows: int32(limit),
	})
	if err != nil {
		return nil, fmt.Errorf("pg: 读取积分核销流水失败: %w", err)
	}
	charges := make([]llmproxy.PointCharge, 0, len(rows))
	for _, row := range rows {
		charges = append(charges, llmproxy.PointCharge{
			ID: row.ID, Day: row.Day.Time, Points: row.Points,
			CostMicroYuan: row.CostMicroYuan, Status: row.Status,
			CreatedAt: row.CreatedAt.Time, UpdatedAt: row.UpdatedAt.Time,
		})
	}
	return charges, nil
}

// RefreshPoints 同步查询一次即刻收的余额并覆盖本地副本，供管理后台的“刷新余额”
// 使用。没有开通收款时返回 false，调用方据此说明这个实例不卖积分。
func (s *Store) RefreshPoints(ctx context.Context, userID string) (bool, error) {
	if s.nowpay == nil {
		return false, nil
	}
	if err := s.nowpay.QueryBalance(ctx, userID); err != nil {
		return true, err
	}
	return true, nil
}

// ReservePoints 在一个事务里比较当天已申请的积分再决定写不写流水。账号的积分
// 余额跨日通用，所以同一账号的核销申请按账号串行，包括跨日结算。
//
// 应扣量由当天累计超额用量与积分面值算出，再减去当天已经申请的积分（含免扣），
// 见 pointBudgetFor。余额副本也在同一个事务与同一把锁里读：副本已知时，可用积分
// 覆盖的部分写一条待核销流水，不够的部分写一条 waived 免扣记录，不追扣（ADR-0104、
// docs/积分规则.md 第 7 条）；免扣记录计入当天已申请量，之后用户充值，结算与补查
// 也不会再为同一段用量申请。可用积分为零时只写免扣记录，不调用即刻收。没有副本时
// 不知道可用积分，按当天尚未申请的差额整额申请；即刻收以余额不足拒绝之后流水记
// failed、安排一次余额查询，下一次结算或待办补查按查到的余额重新收口。
func (s *Store) ReservePoints(ctx context.Context, charge nowpay.Charge) (nowpay.Charge, bool, error) {
	if charge.CostMicroYuan <= 0 || charge.UserID == "" || charge.ID == "" {
		return nowpay.Charge{}, false, nil
	}
	// 没有配置即刻收商品时没有换算比例，也不该产生待办；这个状态下 ReservePoints
	// 从结算路径上也走不到，判空是为了让 nil 执行器不把进程带崩。
	if s.nowpay == nil {
		return nowpay.Charge{}, false, nil
	}
	date, err := pgDate(charge.Day)
	if err != nil {
		return nowpay.Charge{}, false, err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nowpay.Charge{}, false, fmt.Errorf("pg: 开始积分核销事务失败: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`,
		quotaLockKey(charge.UserID)); err != nil {
		return nowpay.Charge{}, false, fmt.Errorf("pg: 锁定账号积分核销失败: %w", err)
	}
	q := db.New(tx)
	ledger, err := s.readPointLedger(ctx, q, charge.UserID, date)
	if err != nil {
		return nowpay.Charge{}, false, err
	}
	perPoint := s.effectivePerPoint()
	grantState, err := readGrantLedger(ctx, q, charge.UserID, date)
	if err != nil {
		return nowpay.Charge{}, false, err
	}
	// owed 是当天还没有被赠送额度或即刻收流水覆盖的差额。先消耗赠送额度，
	// 剩余差额再发给即刻收（或按余额副本收口并免扣）。
	owed := pointBudgetFor(charge.CostMicroYuan, ledger.applied+grantState.appliedDay(), -1, perPoint).Due
	grantSpend := min(owed, grantState.available())
	if grantSpend > 0 {
		if err := q.AddPointGrantSpend(ctx, db.AddPointGrantSpendParams{
			UserID: charge.UserID, Day: date, Points: grantSpend, WaivedPoints: 0,
		}); err != nil {
			return nowpay.Charge{}, false, fmt.Errorf("pg: 记录赠送积分扣减失败: %w", err)
		}
		owed -= grantSpend
	}
	points := owed
	if ledger.balanceKnown {
		freeLimit, _, err := s.accountLimit(ctx, q, charge.UserID)
		if err != nil {
			return nowpay.Charge{}, false, err
		}
		_, available, err := s.availablePoolsAcrossDays(ctx, q, charge.UserID, date, freeLimit, grantState.available()-grantSpend, ledger.available())
		if err != nil {
			return nowpay.Charge{}, false, err
		}
		points = pointBudgetFor(charge.CostMicroYuan, ledger.applied+grantState.appliedDay()+grantSpend, available, perPoint).Due
	}
	if waived := owed - points; waived > 0 {
		if err := q.InsertWaivedCharge(ctx, db.InsertWaivedChargeParams{
			ID: waivedChargeID(charge.ID), UserID: text(charge.UserID), Day: date,
			Points: waived, CostMicroYuan: charge.CostMicroYuan,
		}); err != nil {
			return nowpay.Charge{}, false, fmt.Errorf("pg: 写入积分免扣记录失败: %w", err)
		}
	}
	if points > 0 {
		charge.Points = points
		if err := q.InsertCharge(ctx, db.InsertChargeParams{
			ID: charge.ID, UserID: text(charge.UserID), Day: date,
			Points: charge.Points, CostMicroYuan: charge.CostMicroYuan,
		}); err != nil {
			return nowpay.Charge{}, false, fmt.Errorf("pg: 写入积分核销流水失败: %w", err)
		}
	}
	if owed <= 0 && grantSpend == 0 {
		return nowpay.Charge{}, false, nil
	}
	if err := tx.Commit(ctx); err != nil {
		return nowpay.Charge{}, false, fmt.Errorf("pg: 提交积分核销流水失败: %w", err)
	}
	if points <= 0 {
		return nowpay.Charge{}, false, nil
	}
	return charge, true, nil
}

// waivedChargeID 由同一次申请的流水号派生免扣记录的编号。免扣记录不发给即刻收，
// 编号只需在本地唯一；带上原流水号便于对账时把两行对上。
func waivedChargeID(chargeID string) string { return "waive_" + chargeID }

// ClaimCharge 认领一笔核销流水：把 claimed_at 推到当前时刻，只有这笔流水仍是
// pending、且上一次认领已经超过租约时才成功。状态保持 pending 而不是 processing：
// 认领之后进程可能退出、请求根本没有发出去，processing 只能按请求号查结果，查不到
// 就一直停在 processing（ADR-0088）。
func (s *Store) ClaimCharge(ctx context.Context, id string, lease time.Duration) (bool, error) {
	if id == "" {
		return false, nil
	}
	seconds := int32(math.Ceil(lease.Seconds()))
	claimed, err := s.q.ClaimCharge(ctx, db.ClaimChargeParams{ID: id, LeaseSeconds: seconds})
	if err != nil {
		return false, fmt.Errorf("pg: 认领核销流水失败: %w", err)
	}
	return claimed > 0, nil
}

// NoteAttempt 记一次全局补查的尝试：attempts 加一、last_attempt_at 推到当前时刻，
// 返回落定之后的状态。补查超过上限的那一次把流水落成 abandoned 并写备注，返回这个
// 状态，调用方据此不再发送；流水在这之间已经被别的路径终结时没有可更新的行，返回
// 空状态，这一份直接丢弃（ADR-0089）。
func (s *Store) NoteAttempt(ctx context.Context, id string, maxAttempts int) (string, error) {
	if id == "" || maxAttempts < 1 {
		return "", nil
	}
	row, err := s.q.NoteChargeAttempt(ctx, db.NoteChargeAttemptParams{
		ID: id, MaxAttempts: int32(maxAttempts),
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return "", nil
	}
	if err != nil {
		return "", fmt.Errorf("pg: 记录核销补查尝试失败: %w", err)
	}
	return row.Status, nil
}

// Unsettled 取账号还没有确认结果的流水，供下一轮对话开工前补查。
func (s *Store) Unsettled(ctx context.Context, userID string, limit int) ([]nowpay.Charge, error) {
	if limit < 1 {
		return nil, nil
	}
	rows, err := s.q.UnsettledCharges(ctx, db.UnsettledChargesParams{UserID: text(userID), MaxRows: int32(limit)})
	if err != nil {
		return nil, err
	}
	return chargesFromRows(rows), nil
}

// UnsettledGlobal 取全局创建早于 before、仍未终结的流水，供每十分钟一次的补查兜底；
// 它不按账号过滤，队列满或进程退出时留下的流水由这里清掉（ADR-0073 所在的整改方案）。
// 取数按上一次尝试时刻轮转，反复失败的流水试过一次就排到后面，积压时更晚的流水也
// 轮得到（ADR-0089）。
func (s *Store) UnsettledGlobal(ctx context.Context, before time.Time, limit int) ([]nowpay.Charge, error) {
	if limit < 1 {
		return nil, nil
	}
	at, err := pgTime(before)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.UnsettledChargesGlobal(ctx, db.UnsettledChargesGlobalParams{
		Before: at, MaxRows: int32(limit),
	})
	if err != nil {
		return nil, err
	}
	return chargesFromRows(rows), nil
}

// chargesFromRows 把流水行转成接口类型，供按账号与全局两个查询共用。
func chargesFromRows(rows []db.NowpayCharge) []nowpay.Charge {
	charges := make([]nowpay.Charge, 0, len(rows))
	for _, row := range rows {
		charges = append(charges, nowpay.Charge{
			ID: row.ID, UserID: row.UserID.String, Day: row.Day.Time.Format("2006-01-02"),
			Points: row.Points, CostMicroYuan: row.CostMicroYuan, Status: row.Status,
		})
	}
	return charges
}

// DeleteExpiredPurchases 分批删除有效期早于 before 的购买入口，返回这一批删除的行数。
func (s *Store) DeleteExpiredPurchases(ctx context.Context, before time.Time, limit int) (int64, error) {
	if limit < 1 {
		return 0, nil
	}
	at, err := pgTime(before)
	if err != nil {
		return 0, err
	}
	return s.q.DeleteExpiredPurchases(ctx, db.DeleteExpiredPurchasesParams{
		Before: at, MaxRows: int32(limit),
	})
}

// DeleteTerminalCharges 分批删除终态（succeeded/failed/abandoned）且更新时间早于
// before 的核销流水，返回这一批删除的行数；pending 与 processing 不删。
func (s *Store) DeleteTerminalCharges(ctx context.Context, before time.Time, limit int) (int64, error) {
	if limit < 1 {
		return 0, nil
	}
	at, err := pgTime(before)
	if err != nil {
		return 0, err
	}
	return s.q.DeleteTerminalCharges(ctx, db.DeleteTerminalChargesParams{
		Before: at, MaxRows: int32(limit),
	})
}

// DeleteOrphanCharges 分批删除删号之后失去归属、一直没有结论的核销流水：即刻收的
// 核销与补查都要带买家标识，user_id 被置空的行补查不到结果，只能按创建时间清掉。
// 返回这一批删除的行数。
func (s *Store) DeleteOrphanCharges(ctx context.Context, before time.Time, limit int) (int64, error) {
	if limit < 1 {
		return 0, nil
	}
	at, err := pgTime(before)
	if err != nil {
		return 0, err
	}
	return s.q.DeleteOrphanCharges(ctx, db.DeleteOrphanChargesParams{
		Before: at, MaxRows: int32(limit),
	})
}

// ChargeStatusCounts 按状态统计核销流水，供每日对账日志发现积压。
func (s *Store) ChargeStatusCounts(ctx context.Context) (map[string]int64, error) {
	rows, err := s.q.ChargeStatusCounts(ctx)
	if err != nil {
		return nil, err
	}
	counts := make(map[string]int64, len(rows))
	for _, row := range rows {
		counts[row.Status] = row.Count
	}
	return counts, nil
}

// DailyChargeReconciliation uses the same free quota and settled usage as chargeNowPay.
func (s *Store) DailyChargeReconciliation(ctx context.Context, day string) ([]nowpay.AccountCharges, error) {
	date, err := pgDate(day)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.DailyChargeReconciliation(ctx, db.DailyChargeReconciliationParams{
		Day: date, DefaultDailyMicroYuan: s.dailyMicroYuan, MicroYuanPerPoint: max(1, s.effectivePerPoint()),
	})
	if err != nil {
		return nil, fmt.Errorf("pg: 读取账号核销对账失败: %w", err)
	}
	accounts := make([]nowpay.AccountCharges, 0, len(rows))
	for _, row := range rows {
		limited := row.DailyMicroYuan > 0
		settled := llmproxy.SplitCost{App: row.AppMicroYuan, Key: row.KeyMicroYuan, AppFree: row.AppFree, AppPaid: row.AppPaid}
		accounts = append(accounts, nowpay.AccountCharges{
			UserID: row.UserID, ChargeableMicroYuan: chargeableMicroYuan(settled, row.DailyMicroYuan, limited),
			Applied: row.Applied, Charged: row.Charged, GrantApplied: row.GrantApplied,
		})
	}
	return accounts, nil
}

// SetStatus 记录一次核销的结果，并返回这次的确认时刻：status 为空时只更新备注，
// 流水停在原状态等下一次补查。核销成功之后写余额副本要用确认时刻做快照的下限，
// 终态行的 updated_at 就是确认时间，比响应里的快照时刻晚，不取它这笔流水会被算成
// “快照之后才确认”，可用积分比实际少一笔直到下一次查询（ADR-0073）。
func (s *Store) SetStatus(ctx context.Context, id, status, note string) (time.Time, error) {
	params := db.SetChargeStatusParams{ID: id, Note: note}
	if status != "" {
		params.Status = pgtype.Text{String: status, Valid: true}
	}
	at, err := s.q.SetChargeStatus(ctx, params)
	if err != nil {
		return time.Time{}, err
	}
	return at.Time, nil
}

// LatestPurchaseLink 返回账号最近一次可用的购买入口：必须是 ready、带链接且没有过期。
// creating 与 failed 的行不展示，用户重新点购买时按幂等键复用或替换（ADR-0074）。
func (s *Store) LatestPurchaseLink(ctx context.Context, userID string, now time.Time) (nowpay.Purchase, bool, error) {
	at, err := pgTime(now)
	if err != nil {
		return nowpay.Purchase{}, false, err
	}
	row, err := s.q.LatestPurchaseLink(ctx, db.LatestPurchaseLinkParams{UserID: text(userID), Now: at})
	if errors.Is(err, pgx.ErrNoRows) {
		return nowpay.Purchase{}, false, nil
	}
	if err != nil {
		return nowpay.Purchase{}, false, err
	}
	return purchaseFromRow(row), true, nil
}

// PurchaseByClientRequestNo 按幂等键读一次购买入口。键在账号内唯一，不是全局唯一。
func (s *Store) PurchaseByClientRequestNo(ctx context.Context, userID, clientRequestNo string) (nowpay.Purchase, bool, error) {
	row, err := s.purchaseQueries(ctx).PurchaseByClientRequestNo(ctx, db.PurchaseByClientRequestNoParams{
		UserID: text(userID), ClientRequestNo: clientRequestNo,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return nowpay.Purchase{}, false, nil
	}
	if err != nil {
		return nowpay.Purchase{}, false, err
	}
	return purchaseFromRow(row), true, nil
}

// CreatePurchaseLink 写入一条 creating 行，purchase_url 为空。同一账号同一幂等键重复
// 写入由唯一索引拒绝，调用方据此判断并发已经有人先建了入口。
func (s *Store) CreatePurchaseLink(ctx context.Context, userID string, purchase nowpay.Purchase) error {
	expires, err := pgTime(purchase.ExpiresAt)
	if err != nil {
		return err
	}
	url := pgtype.Text{}
	if purchase.URL != "" {
		url = pgtype.Text{String: purchase.URL, Valid: true}
	}
	return s.purchaseQueries(ctx).InsertPurchaseLink(ctx, db.InsertPurchaseLinkParams{
		OutRequestNo: purchase.OutRequestNo, ClientRequestNo: purchase.ClientRequestNo,
		UserID: text(userID), SkuID: purchase.SKU,
		State:       pgtype.Text{String: purchase.State, Valid: purchase.State != ""},
		PurchaseUrl: url, ExpiresAt: expires,
	})
}

// ReplacePurchaseLink 替换同一个幂等键的行并回到 creating。创单失败重试时传入行里
// 已有的 out_request_no，同一个幂等号重试不会在即刻收侧产生第二笔创单；只有链接
// 过期或更换入口时才用新的 out_request_no。
func (s *Store) ReplacePurchaseLink(ctx context.Context, userID string, purchase nowpay.Purchase) error {
	expires, err := pgTime(purchase.ExpiresAt)
	if err != nil {
		return err
	}
	updated, err := s.purchaseQueries(ctx).ReplacePurchaseLink(ctx, db.ReplacePurchaseLinkParams{
		OutRequestNo: purchase.OutRequestNo, SkuID: purchase.SKU,
		ExpiresAt: expires, UserID: text(userID), ClientRequestNo: purchase.ClientRequestNo,
	})
	if err == nil && updated == 0 {
		return pgx.ErrNoRows
	}
	return err
}

// ReadyPurchaseLink 把 creating 行更新成 ready，写入托管购买页链接与真实有效期。
func (s *Store) ReadyPurchaseLink(ctx context.Context, outRequestNo, url string, expiresAt time.Time) error {
	expires, err := pgTime(expiresAt)
	if err != nil {
		return err
	}
	updated, err := s.q.ReadyPurchaseLink(ctx, db.ReadyPurchaseLinkParams{
		PurchaseUrl: pgtype.Text{String: url, Valid: url != ""},
		ExpiresAt:   expires, OutRequestNo: outRequestNo,
	})
	if err == nil && updated == 0 {
		return pgx.ErrNoRows
	}
	return err
}

// FailPurchaseLink 把 creating 行更新成 failed，保留原 out_request_no 供下一次点击重试。
func (s *Store) FailPurchaseLink(ctx context.Context, outRequestNo string) error {
	return s.q.FailPurchaseLink(ctx, outRequestNo)
}

type purchaseTxKey struct{}

func (s *Store) purchaseQueries(ctx context.Context) *db.Queries {
	if q, ok := ctx.Value(purchaseTxKey{}).(*db.Queries); ok {
		return q
	}
	return s.q
}

// LockPurchase 限时认领购买入口。回调只用同一事务读写本地占位，返回后才调用网关。
func (s *Store) LockPurchase(ctx context.Context, userID, clientRequestNo string, fn func(context.Context) error) error {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("pg: 开始购买入口事务失败: %w", err)
	}
	defer tx.Rollback(ctx)
	key := "nowpay:purchase:" + userID + ":" + clientRequestNo
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, key); err != nil {
		return fmt.Errorf("pg: 锁定购买入口失败: %w", err)
	}
	if err := fn(context.WithValue(ctx, purchaseTxKey{}, s.q.WithTx(tx))); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// purchaseFromRow 把购买入口行转成接口类型；user_id 在删号之后为空，这里不返回它。
func purchaseFromRow(row db.NowpayPurchase) nowpay.Purchase {
	return nowpay.Purchase{
		OutRequestNo: row.OutRequestNo, ClientRequestNo: row.ClientRequestNo,
		SKU: row.SkuID, State: row.State,
		URL: row.PurchaseUrl.String, ExpiresAt: row.ExpiresAt.Time,
	}
}

// text 把非空账号编号写成可空文本；流水与购买入口这两张表在删号之后只解除关联，
// 不删行，余额副本随账号一起删除。
func text(value string) pgtype.Text {
	return pgtype.Text{String: value, Valid: value != ""}
}

// chargeNowPay 算出当天累计应当由即刻收积分承担的积分子单位，交给核销执行器；
// 执行器再减去当天已申请的积分，只补差额（ADR-0067、ADR-0072）。
//
// 应用门先用当天免费额度，超出部分才折成积分；开放门的用量整额由购买积分承担，
// 不享免费额度（ADR-0156 决定 4）。没有配置每日额度时应用门不产生扣费，但开放门
// 的用量仍然要收。累计量只算已经结算的成本：在途预留还没有产生实际费用，算进去
// 会让并发请求多扣积分（ADR-0071）。
func (s *Store) chargeNowPay(ctx context.Context, userID, day string, date pgtype.Date) {
	limit, limited, err := s.accountLimit(ctx, s.q, userID)
	if err != nil {
		s.log.Error("read the daily quota for nowpay", "user_id", userID, "error", err)
		return
	}
	settled, err := settledCostSplit(ctx, s.q, userID, date, "")
	if err != nil {
		s.log.Error("read the settled cost for nowpay", "user_id", userID, "error", err)
		return
	}
	if chargeable := chargeableMicroYuan(settled, limit, limited); chargeable > 0 {
		grantState, err := readGrantLedger(ctx, s.q, userID, date)
		if err != nil {
			s.log.Error("read the grant ledger for nowpay", "user_id", userID, "error", err)
			return
		}
		nowpayApplied, err := nowpayAppliedForDay(ctx, s.q, userID, date)
		if err != nil {
			s.log.Error("read the applied points for nowpay", "user_id", userID, "error", err)
			return
		}
		if nowpay.Points(chargeable, s.effectivePerPoint()) > grantState.appliedDay()+nowpayApplied {
			s.nowpay.Record(ctx, userID, day, chargeable)
		}
	}
}

// chargeableMicroYuan 与余额占用、每日消费上限及对账共用同一份费用分配。
func chargeableMicroYuan(used llmproxy.SplitCost, limit int64, limited bool) int64 {
	return used.Chargeable(limit, limited)
}
