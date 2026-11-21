package btctx

import (
	"encoding/binary"
	"errors"
	"fmt"
)

// MaxSize is the largest length a CompactSize may give for a vector, as in Bitcoin Core's
// serialize.h. Anything larger is refused before any memory is set aside for it.
const MaxSize = 0x02000000

// Errors that Parse can return, wrapped with the offset where the problem was found. Compare
// with errors.Is.
var (
	// ErrTruncated means the data ended before the transaction did.
	ErrTruncated = errors.New("data ends before the transaction does")
	// ErrNonCanonicalCompactSize means a length or count was encoded with more bytes than it
	// needs. Bitcoin Core refuses these, so the same transaction can't have two encodings.
	ErrNonCanonicalCompactSize = errors.New("non-canonical CompactSize")
	// ErrSizeTooLarge means a length or count was larger than MaxSize.
	ErrSizeTooLarge = errors.New("CompactSize larger than MaxSize")
	// ErrTooManyItems means a count promised more items than the remaining data could hold.
	ErrTooManyItems = errors.New("count larger than the remaining data could hold")
	// ErrSuperfluousWitness means the witness flag was set but every witness was empty.
	ErrSuperfluousWitness = errors.New("superfluous witness record")
	// ErrUnknownFlag means the SegWit flag byte had bits Bitcoin doesn't define.
	ErrUnknownFlag = errors.New("unknown transaction optional data")
	// ErrTrailingData means there were bytes left after the transaction.
	ErrTrailingData = errors.New("data continues after the transaction")
)

// reader reads Bitcoin's serialization from a byte slice, never past its end.
type reader struct {
	data []byte
	pos  int
}

func (r *reader) remaining() int { return len(r.data) - r.pos }

func (r *reader) fail(err error) error {
	return fmt.Errorf("at byte %d: %w", r.pos, err)
}

func (r *reader) bytes(n int) ([]byte, error) {
	if n < 0 || n > r.remaining() {
		return nil, r.fail(ErrTruncated)
	}
	b := r.data[r.pos : r.pos+n]
	r.pos += n
	return b, nil
}

func (r *reader) byte() (byte, error) {
	b, err := r.bytes(1)
	if err != nil {
		return 0, err
	}
	return b[0], nil
}

func (r *reader) uint32() (uint32, error) {
	b, err := r.bytes(4)
	if err != nil {
		return 0, err
	}
	return binary.LittleEndian.Uint32(b), nil
}

func (r *reader) uint64() (uint64, error) {
	b, err := r.bytes(8)
	if err != nil {
		return 0, err
	}
	return binary.LittleEndian.Uint64(b), nil
}

// compactSize reads a CompactSize, refusing any encoding longer than it needs, as Bitcoin Core's
// ReadCompactSize does.
func (r *reader) compactSize() (uint64, error) {
	start := r.pos
	first, err := r.byte()
	if err != nil {
		return 0, err
	}
	var value, least uint64
	switch first {
	case 0xfd:
		b, err := r.bytes(2)
		if err != nil {
			return 0, err
		}
		value, least = uint64(binary.LittleEndian.Uint16(b)), 0xfd
	case 0xfe:
		v, err := r.uint32()
		if err != nil {
			return 0, err
		}
		value, least = uint64(v), 0x10000
	case 0xff:
		v, err := r.uint64()
		if err != nil {
			return 0, err
		}
		value, least = v, 0x100000000
	default:
		return uint64(first), nil
	}
	if value < least {
		r.pos = start
		return 0, r.fail(ErrNonCanonicalCompactSize)
	}
	return value, nil
}

// count reads a CompactSize count of items, each at least minItemSize bytes long, and refuses one
// that the remaining data couldn't hold. That bound is what keeps a hostile count from making
// Parse set aside gigabytes for a few bytes of input.
func (r *reader) count(minItemSize int) (int, error) {
	start := r.pos
	n, err := r.compactSize()
	if err != nil {
		return 0, err
	}
	if n > MaxSize {
		r.pos = start
		return 0, r.fail(ErrSizeTooLarge)
	}
	// Neither length can be negative, and n is at most MaxSize, so nothing here can overflow.
	if n*uint64(minItemSize) > uint64(r.remaining()) { // #nosec G115 -- lengths, never negative
		r.pos = start
		return 0, r.fail(ErrTooManyItems)
	}
	return int(n), nil
}

// varBytes reads a CompactSize length and then that many bytes, as a copy.
func (r *reader) varBytes() ([]byte, error) {
	n, err := r.count(1)
	if err != nil {
		return nil, err
	}
	b, err := r.bytes(n)
	if err != nil {
		return nil, err
	}
	return append([]byte(nil), b...), nil
}

// appendCompactSize appends n's shortest CompactSize encoding to b.
func appendCompactSize(b []byte, n uint64) []byte {
	switch {
	case n < 0xfd:
		return append(b, byte(n))
	case n <= 0xffff:
		return binary.LittleEndian.AppendUint16(append(b, 0xfd), uint16(n))
	case n <= 0xffffffff:
		return binary.LittleEndian.AppendUint32(append(b, 0xfe), uint32(n))
	default:
		return binary.LittleEndian.AppendUint64(append(b, 0xff), n)
	}
}

func appendVarBytes(b, v []byte) []byte {
	return append(appendCompactSize(b, uint64(len(v))), v...)
}
