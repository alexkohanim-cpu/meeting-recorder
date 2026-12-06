"""Participant lists imported for name spelling (voices.parse_names). flutter_app/test/names_list_test.dart
checks the Dart port against the same files and the same answers."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import voices  # noqa: E402

HERE = Path(__file__).resolve().parent / "fixtures" / "names"
WANT = {
    "plain.txt": ["Jordan Lee", "Sam Park", "Pat Smith-Jones"],
    "teams.csv": ["Jordan Lee", "Riley Chen"],
    "roster.csv": ["Ana García", "Mary Ann O'Neil"],
    "zoom.csv": ["Dev Patel", "Taylor Kim"],
    "nohead.csv": ["Jordan Lee", "Sam Park"],
}


def test_files():
    for name, want in WANT.items():
        text = voices.decode_text((HERE / name).read_bytes())
        assert voices.parse_names(text, csv_like=name.endswith(".csv")) == want, name


def test_add_keeps_one_of_each(tmp_path):
    assert voices.add_staff_names(["Jordan Lee", "Sam Park"], "a.txt", lib=tmp_path) == 2
    assert voices.add_staff_names(["jordan lee", "Riley Chen"], "b.csv", lib=tmp_path) == 1
    assert voices.staff_names(tmp_path) == ["Jordan Lee", "Riley Chen", "Sam Park"]
