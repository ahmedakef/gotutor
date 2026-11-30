package serialize

import (
	"bytes"
	"encoding/binary"
)

// A program built to run on a simulated clock (dlv.FakeTimeTag) writes a playback header before
// each write to stdout or stderr: "\x00\x00PB", the simulated time as a big-endian int64 of
// nanoseconds since 1970, and the length of the write as a big-endian uint32.
var playbackMagic = []byte{0, 0, 'P', 'B'}

const playbackHeaderLen = 4 + 8 + 4

// removePlaybackHeaders returns what the program wrote without the playback headers. Output that
// doesn't start with one is returned as is.
func removePlaybackHeaders(output []byte) []byte {
	if !bytes.HasPrefix(output, playbackMagic) {
		return output
	}
	text := make([]byte, 0, len(output))
	for len(output) > 0 {
		i := bytes.Index(output, playbackMagic)
		if i < 0 {
			// written without a header, e.g. with a raw write system call
			return append(text, output...)
		}
		text = append(text, output[:i]...)
		output = output[i:]
		if len(output) < playbackHeaderLen {
			// the header is cut short, e.g. the program was killed while writing it
			return text
		}
		n := int(binary.BigEndian.Uint32(output[playbackHeaderLen-4 : playbackHeaderLen]))
		output = output[playbackHeaderLen:]
		// the write can be cut short too. It's taken by its length, not up to the next header,
		// because it can contain the magic bytes itself.
		n = min(n, len(output))
		text = append(text, output[:n]...)
		output = output[n:]
	}
	return text
}
