package objectstore

import "context"

// faultStore 在内存实现之上按用例注入失败：列目录、分页列举、复制与删除可以分别
// 指定错误；listed 非空时列目录直接返回这份清单，用来给出零写入时间这类内存实现
// 自己造不出的对象。
type faultStore struct {
	*Memory
	listed        []Object
	listErr       error
	listPageErr   error
	listPageErrAt int
	listPageCalls int
	lastLimit     int
	// listedPages 非空时按顺序作为每次分页列举的结果，用来把“只存在于盘点结果里”
	// 的对象交给对账，模拟列出之后对象已被删掉的竞态。
	listedPages [][]Object
	copyErr     map[string]error
	removeErr   map[string]error
}

func (s *faultStore) List(ctx context.Context, prefix string) ([]Object, error) {
	if s.listErr != nil {
		return nil, s.listErr
	}
	if s.listed != nil {
		return append([]Object(nil), s.listed...), nil
	}
	return s.Memory.List(ctx, prefix)
}

// ListPage 依次返回 listedPages，或者在第 listPageErrAt 次调用开始返回
// listPageErr，用来构造“翻到第二页时存储出错”这种只有分页才会出现的失败。
func (s *faultStore) ListPage(ctx context.Context, prefix, after string, limit int) ([]Object, error) {
	s.listPageCalls++
	s.lastLimit = limit
	if s.listPageErr != nil && (s.listPageErrAt <= 0 || s.listPageCalls >= s.listPageErrAt) {
		return nil, s.listPageErr
	}
	if len(s.listedPages) > 0 {
		if s.listPageCalls > len(s.listedPages) {
			return nil, nil
		}
		return append([]Object(nil), s.listedPages[s.listPageCalls-1]...), nil
	}
	return s.Memory.ListPage(ctx, prefix, after, limit)
}

func (s *faultStore) Copy(ctx context.Context, src, dst string) error {
	if err := s.copyErr[src]; err != nil {
		return err
	}
	return s.Memory.Copy(ctx, src, dst)
}

func (s *faultStore) Remove(ctx context.Context, key string) error {
	if err := s.removeErr[key]; err != nil {
		return err
	}
	return s.Memory.Remove(ctx, key)
}
