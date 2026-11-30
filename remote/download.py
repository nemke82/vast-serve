"""download.py REPO REV DEST [PATTERN...]: fetch a Hugging Face repo at a fixed revision. Resumes."""
import os
import sys

os.environ.setdefault("HF_XET_HIGH_PERFORMANCE", "1")
os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")
from huggingface_hub import snapshot_download  # noqa: E402

repo, rev, dest, *patterns = sys.argv[1:]
snapshot_download(repo_id=repo, revision=rev, local_dir=dest, max_workers=8, allow_patterns=patterns or None)
