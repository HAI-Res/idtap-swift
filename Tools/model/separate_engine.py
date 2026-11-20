"""The separation chain of the training pool (atsl scripts/separate_corpus.py): a denoise roformer, then
BS-Roformer ep 317 for the voice. Models stay loaded, so a long-running worker pays the load once."""
from __future__ import annotations

import re, subprocess
from pathlib import Path

DENOISE = "denoise_mel_band_roformer_aufr33_sdr_27.9959.ckpt"
VOCALS = "model_bs_roformer_ep_317_sdr_12.9755.ckpt"


def _tag(name):                       # audio-separator names: {base}_({stem})_{model}; the last group is this pass's
    g = re.findall(r"\(([^)]+)\)", name)
    return g[-1].lower() if g else ""


class Chain:
    def __init__(self, model_dir):
        self.model_dir, self.den, self.sep = str(model_dir), None, None

    def load(self, work):
        import librosa
        if not getattr(librosa.get_duration, "_patched", False):      # audio-separator still passes filename=
            gd = librosa.get_duration

            def get_duration(*x, **k):
                if "filename" in k:
                    k["path"] = k.pop("filename")
                return gd(*x, **k)
            get_duration._patched = True
            librosa.get_duration = get_duration
        from audio_separator.separator import Separator
        if self.den is None:
            self.den = Separator(output_dir=str(work), model_file_dir=self.model_dir, output_format="wav")
            self.den.load_model(model_filename=DENOISE)
            self.sep = Separator(output_dir=str(work), model_file_dir=self.model_dir, output_format="wav")
            self.sep.load_model(model_filename=VOCALS)
        self._hook()
        for s in (self.den, self.sep):                                  # one work dir per job
            s.output_dir = str(work)
            if getattr(s, "model_instance", None) is not None:
                s.model_instance.output_dir = str(work)

    def _hook(self):
        """The separator's own step loop (tqdm in mdxc_separator) reports to self._progress, about once a percent."""
        try:
            from audio_separator.separator.architectures import mdxc_separator as m
        except ImportError:
            return
        if getattr(m.tqdm, "_idtap", False):
            return
        chain, tq = self, m.tqdm

        def tqdm(it, *a, **k):
            try:
                total = len(it)
            except TypeError:
                return tq(it, *a, **k)

            def gen():
                step = max(total // 100, 1)
                for i, x in enumerate(it):
                    yield x
                    if (i + 1) % step == 0 or i + 1 == total:
                        chain._progress(i + 1, total)
            return gen()
        tqdm._idtap = True
        m.tqdm = tqdm

    _progress = staticmethod(lambda done, total: None)

    def run(self, audio, work, progress=lambda *a, **k: None):
        """audio (any format ffmpeg reads) -> path of the mono-compatible vocal stem wav in `work`."""
        work = Path(work); work.mkdir(parents=True, exist_ok=True)
        wav = work / "input.wav"
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(audio), "-ac", "2", "-ar", "44100", str(wav)], check=True)
        self.load(work)
        self._progress = lambda done, total: progress("steps", done=done, total=total)
        progress("denoise")
        outs = {_tag(o): work / Path(o).name for o in self.den.separate(str(wav))}
        if "dry" not in outs:
            raise RuntimeError(f"denoise pass returned {sorted(outs)}")
        progress("separate")
        outs = {_tag(o): work / Path(o).name for o in self.sep.separate(str(outs["dry"]))}
        if "vocals" not in outs:
            raise RuntimeError(f"vocal pass returned {sorted(outs)}")
        return outs["vocals"]
