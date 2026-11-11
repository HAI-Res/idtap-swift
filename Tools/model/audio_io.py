"""Read a recording the same way in every model helper (idtap_transcribe.py, idtap_voice_preset.py).

libsndfile (soundfile) reads WAV, AIFF, FLAC, Ogg/Opus and MP3. Anything else, such as m4a/AAC, is
decoded by macOS's own afconvert first. librosa's audioread fallback is never used: it decoded m4a
differently from afconvert, so an m4a that worked for Make Voice could fail in Transcribe.
"""
import os
import subprocess
import tempfile


def load(path, sr, librosa):
    """(mono float32 samples at sr, sr). librosa is passed in: each helper runs in its own venv."""
    import soundfile as sf
    try:
        sf.info(path)
        readable = True
    except Exception:                                               # noqa: BLE001  (libsndfile can't read it)
        readable = False
    if readable:
        return librosa.load(path, sr=sr, mono=True)
    with tempfile.TemporaryDirectory() as tmp:
        wav = os.path.join(tmp, 'decoded.wav')
        r = subprocess.run(['/usr/bin/afconvert', '-f', 'WAVE', '-d', 'LEF32', path, wav], capture_output=True, text=True)
        if r.returncode != 0 or not os.path.exists(wav):
            raise OSError(f'not a recording macOS can decode ({(r.stderr or "").strip()[-200:] or "afconvert failed"})')
        return librosa.load(wav, sr=sr, mono=True)
