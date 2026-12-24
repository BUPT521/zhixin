package objectstore

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// Dir 把对象写到本地目录，用于没有配置对象存储的开发环境。键里的斜杠就是
// 目录层级，部署时给它一个不在代码目录里的路径。
type Dir struct {
	root string
}

// NewDir 准备根目录；root 为空时返回错误，避免字节悄悄写进当前目录。
func NewDir(root string) (*Dir, error) {
	if strings.TrimSpace(root) == "" {
		return nil, errors.New("objectstore: 本地目录为空")
	}
	if err := os.MkdirAll(root, 0o750); err != nil {
		return nil, fmt.Errorf("objectstore: 建本地目录失败: %w", err)
	}
	return &Dir{root: root}, nil
}

// path 把键映射到根目录下的文件。键必须是目录内的相对路径，带 .. 的键
// 一律拒绝，免得一次改名写到目录之外。
func (d *Dir) path(key string) (string, error) {
	rel := filepath.FromSlash(key)
	if key == "" || !filepath.IsLocal(rel) {
		return "", fmt.Errorf("objectstore: 键 %q 不是目录内的相对路径", key)
	}
	return filepath.Join(d.root, rel), nil
}

func (d *Dir) Put(_ context.Context, key string, data io.Reader, info Info) error {
	path, err := d.path(key)
	if err != nil {
		return err
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o750); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".part-*")
	if err != nil {
		return err
	}
	defer func() {
		_ = tmp.Close()
		_ = os.Remove(tmp.Name())
	}()
	n, err := io.Copy(tmp, data)
	if err != nil {
		return err
	}
	if n != info.Size {
		return fmt.Errorf("objectstore: 实际写入 %d 字节，与声明的 %d 不符", n, info.Size)
	}
	if err := tmp.Sync(); err != nil {
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	// 先写临时文件再改名：读取方不会看到写了一半的对象。
	return os.Rename(tmp.Name(), path)
}

func (d *Dir) Copy(ctx context.Context, src, dst string) error {
	rc, info, err := d.Open(ctx, src)
	if err != nil {
		return err
	}
	defer rc.Close()
	return d.Put(ctx, dst, rc, info)
}

func (d *Dir) Open(_ context.Context, key string) (io.ReadCloser, Info, error) {
	path, err := d.path(key)
	if err != nil {
		return nil, Info{}, err
	}
	f, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, Info{}, ErrNotFound
	}
	if err != nil {
		return nil, Info{}, err
	}
	st, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return nil, Info{}, err
	}
	return f, Info{Size: st.Size()}, nil
}

// OpenRange reads an inclusive byte range [start, end] (end < 0 reads to EOF).
// Info.Size always reports the full object size.
func (d *Dir) OpenRange(_ context.Context, key string, start, end int64) (io.ReadCloser, Info, error) {
	if start < 0 || (end >= 0 && end < start) {
		return nil, Info{}, errors.New("objectstore: invalid byte range")
	}
	path, err := d.path(key)
	if err != nil {
		return nil, Info{}, err
	}
	f, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, Info{}, ErrNotFound
	}
	if err != nil {
		return nil, Info{}, err
	}
	st, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return nil, Info{}, err
	}
	total := st.Size()
	if start >= total {
		_ = f.Close()
		return nil, Info{Size: total}, errors.New("objectstore: byte range out of bounds")
	}
	if end < 0 || end >= total {
		end = total - 1
	}
	if _, err := f.Seek(start, io.SeekStart); err != nil {
		_ = f.Close()
		return nil, Info{}, err
	}
	return struct {
		io.Reader
		io.Closer
	}{
		Reader: io.LimitReader(f, end-start+1),
		Closer: f,
	}, Info{Size: total}, nil
}

func (d *Dir) Stat(_ context.Context, key string) (Info, error) {
	path, err := d.path(key)
	if err != nil {
		return Info{}, err
	}
	st, err := os.Stat(path)
	if errors.Is(err, fs.ErrNotExist) {
		return Info{}, ErrNotFound
	}
	if err != nil {
		return Info{}, err
	}
	return Info{Size: st.Size(), ModTime: st.ModTime()}, nil
}

func (d *Dir) Remove(_ context.Context, key string) error {
	path, err := d.path(key)
	if err != nil {
		return err
	}
	if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

func (d *Dir) RemovePrefix(_ context.Context, prefix string) error {
	if prefix == "" {
		return errors.New("objectstore: 拒绝删除空前缀")
	}
	path, err := d.path(strings.TrimSuffix(prefix, "/"))
	if err != nil {
		return err
	}
	if err := os.RemoveAll(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	// 账号目录删掉之后，上一级目录可能空了；空目录留着无碍，不在这里递归清理。
	return nil
}

// List 按前缀列出对象。前缀按斜杠分段，最后一段可能只是键的开头，所以走前缀
// 所在的目录、再按完整前缀过滤；前缀目录不存在时返回空切片，不算错误。
func (d *Dir) List(ctx context.Context, prefix string) ([]Object, error) {
	if prefix == "" {
		return nil, errors.New("objectstore: 拒绝列出空前缀")
	}
	var dirKey string
	if strings.HasSuffix(prefix, "/") {
		dirKey = strings.TrimSuffix(prefix, "/")
	} else if i := strings.LastIndex(prefix, "/"); i >= 0 {
		dirKey = prefix[:i]
	}
	root := d.root
	if dirKey != "" {
		rel := filepath.FromSlash(dirKey)
		if !filepath.IsLocal(rel) {
			return nil, fmt.Errorf("objectstore: 前缀 %q 不在根目录内", dirKey)
		}
		root = filepath.Join(d.root, rel)
	}
	out := make([]Object, 0)
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		if entry.IsDir() || strings.HasPrefix(entry.Name(), ".part-") {
			return nil
		}
		rel, err := filepath.Rel(d.root, path)
		if err != nil {
			return err
		}
		key := filepath.ToSlash(rel)
		if !strings.HasPrefix(key, prefix) {
			return nil
		}
		info, err := entry.Info()
		if errors.Is(err, fs.ErrNotExist) {
			// 扫描期间对象被移走时仍需继续列举同级的其余对象。
			return nil
		}
		if err != nil {
			return err
		}
		out = append(out, Object{Key: key, ModTime: info.ModTime()})
		return nil
	})
	return out, err
}

// ListPage 按键升序返回 prefix 下大于 after 的至多 limit 个对象。本地目录实现
// 先整份列出再截取：它只用于开发与测试，生产用 S3 的分页列举。
func (d *Dir) ListPage(ctx context.Context, prefix, after string, limit int) ([]Object, error) {
	if limit <= 0 {
		return nil, nil
	}
	objects, err := d.List(ctx, prefix)
	if err != nil {
		return nil, err
	}
	// WalkDir 按各层目录名排序，游标比较的是带斜杠的完整键。
	slices.SortFunc(objects, func(a, b Object) int { return strings.Compare(a.Key, b.Key) })
	out := make([]Object, 0, min(limit, len(objects)))
	for _, obj := range objects {
		if obj.Key <= after {
			continue
		}
		out = append(out, obj)
		if len(out) >= limit {
			break
		}
	}
	return out, nil
}

func (d *Dir) Ping(_ context.Context) error {
	st, err := os.Stat(d.root)
	if err != nil {
		return fmt.Errorf("objectstore: 本地目录不可用: %w", err)
	}
	if !st.IsDir() {
		return fmt.Errorf("objectstore: %s 不是目录", d.root)
	}
	return nil
}
