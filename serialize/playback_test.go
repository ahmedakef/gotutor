package serialize

import (
	"encoding/binary"
	"testing"
)

// playbackWrite returns data with the playback header a program on the simulated clock writes
// before it
func playbackWrite(nanos int64, data string) string {
	header := make([]byte, playbackHeaderLen)
	copy(header, playbackMagic)
	binary.BigEndian.PutUint64(header[4:], uint64(nanos))
	binary.BigEndian.PutUint32(header[12:], uint32(len(data)))
	return string(header) + data
}

func TestRemovePlaybackHeaders(t *testing.T) {
	const start = 1257894000000000000 // when the simulated clock starts
	tests := []struct {
		name   string
		output string
		want   string
	}{
		{
			name:   "no headers",
			output: "hello\nworld\n",
			want:   "hello\nworld\n",
		},
		{
			name:   "empty",
			output: "",
			want:   "",
		},
		{
			name:   "writes with headers",
			output: playbackWrite(start, "hello\n") + playbackWrite(start+1e9, "world\n"),
			want:   "hello\nworld\n",
		},
		{
			name:   "an empty write",
			output: playbackWrite(start, "") + playbackWrite(start, "hello\n"),
			want:   "hello\n",
		},
		{
			name:   "a write that contains the magic bytes",
			output: playbackWrite(start, "a\x00\x00PBb") + playbackWrite(start, "c"),
			want:   "a\x00\x00PBbc",
		},
		{
			name:   "text written without a header between writes",
			output: playbackWrite(start, "hello\n") + "raw\n" + playbackWrite(start, "world\n"),
			want:   "hello\nraw\nworld\n",
		},
		{
			name:   "a write cut short",
			output: playbackWrite(start, "hello\n")[:playbackHeaderLen+3],
			want:   "hel",
		},
		{
			name:   "a header cut short",
			output: playbackWrite(start, "hello\n") + playbackWrite(start, "world\n")[:5],
			want:   "hello\n",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := string(removePlaybackHeaders([]byte(tt.output))); got != tt.want {
				t.Errorf("got %q, want %q", got, tt.want)
			}
		})
	}
}
