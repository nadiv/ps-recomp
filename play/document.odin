// Discs picked through Android's system picker. One is in library.tsv by
// its document's URI, which only the app's activity can open
// (android/src/org/psrecomp/play/PlayActivity.java). The activity keeps
// <data>/documents.tsv, a row per document: its URI, then the path it is
// read by in this process, "" when it cannot be opened now; columns after
// are the activity's own. That path is the document's kept copy if it has
// one, else its descriptor's name (core/disc fd_android.odin), else, for a
// cue sheet, a cue sheet the activity wrote over its .bin files'
// descriptors. The activity writes the file before the game's code starts
// and again on each pick, so a URI the file has no row for is a missing
// disc. Nothing else makes a URI, so on other systems every path is its
// own.
package play

import "core:os"
import "core:path/filepath"
import "core:strings"
import "ps:core"
import "ps:core/disc"

DOCUMENT_SCHEME :: "content://"

// The path the disc image at path is read by, in temp memory: a document's
// (documents.tsv), "" when it has none or the file cannot be read; any
// other path itself.
image_path :: proc(path: string) -> string {
	if !strings.has_prefix(path, DOCUMENT_SCHEME) {
		return path
	}
	return document_column(path, 1)
}

// The file name the disc image at path goes by, in temp memory: a
// document's display name (documents.tsv), "" when it has none; any other
// path itself, as its last element is its name.
image_name :: proc(path: string) -> string {
	if !strings.has_prefix(path, DOCUMENT_SCHEME) {
		return path
	}
	return document_column(path, 2)
}

// Column col of uri's documents.tsv row (0 the URI itself), in temp
// memory; "" when the file, the row or the column is missing.
@(private = "file")
document_column :: proc(uri: string, col: int) -> string {
	assert(col > 0)
	data := core.data_dir(context.temp_allocator) or_else ""
	if data == "" {
		return ""
	}
	index, _ := filepath.join({data, "documents.tsv"}, context.temp_allocator)
	text, err := os.read_entire_file(index, context.temp_allocator)
	if err != nil {
		return ""
	}
	rest := string(text)
	for line in strings.split_lines_iterator(&rest) {
		// col + 2 parts: column col is whole, the rest of the row after it.
		fields := strings.split_n(line, "\t", col + 2, context.temp_allocator)
		if fields[0] == uri {
			return fields[col] if col < len(fields) else ""
		}
	}
	return ""
}

// The file info of the disc image at path, in temp memory: a document's by
// its open file, as its descriptor's name may not be one stat can follow.
image_stat :: proc(path: string) -> (fi: os.File_Info, err: os.Error) {
	read := image_path(path)
	if read == path {
		return os.stat(path, context.temp_allocator)
	}
	f := disc.open_file(read) or_return
	defer os.close(f)
	return os.fstat(f, context.temp_allocator)
}
