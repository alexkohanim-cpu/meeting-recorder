"""engine.process up to the speakers (words, fill_gaps, assign_with_prints), for comparing with
flutter_app/tool/process_check.dart on the same recording.

    python tests/process_golden.py <audio.wav> <out.json> [people]
"""
import json
import sys
import time
from pathlib import Path

import soundfile as sf

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import engine  # noqa: E402
import speakers  # noqa: E402

audio, rate = sf.read(sys.argv[1], dtype="float32")
people = int(sys.argv[3]) if len(sys.argv) > 3 else 0
start = time.time()
words = engine.read_words(audio, engine.ASR_NAME, "", lambda *a: None)
words = engine.fill_gaps(words, engine.read_words(audio, engine.FILL_NAME, "", lambda *a: None))
speakers.assign_with_prints(engine.normalize(audio), words, engine.VOICE_MODEL, people)
Path(sys.argv[2]).write_text(json.dumps(words), encoding="utf-8")
print(f"python: {len(words)} words, {len({w['spk'] for w in words})} speakers in {time.time() - start:.0f} s")
