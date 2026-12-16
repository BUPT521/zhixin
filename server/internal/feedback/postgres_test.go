package feedback

import (
	"testing"
)

type TestStore struct {
	Repository
}

// 由外部测试包装配，避免业务包反向导入 pg。
var OpenTestStore func(*testing.T, ...string) *TestStore

func (s *TestStore) snapshot(t *testing.T) []Item {
	t.Helper()
	rows, _, err := s.ListFeedback(t.Context(), "", MaxRetainedItems, 0)
	if err != nil {
		t.Fatal(err)
	}
	var items []Item
	for _, row := range rows {
		item, err := s.FeedbackByID(t.Context(), row.ID)
		if err != nil {
			t.Fatal(err)
		}
		items = append(items, item)
	}
	return items
}
