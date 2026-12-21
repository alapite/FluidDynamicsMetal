"""Keep qualification snapshots separate from the original V7 investigation."""
import os
from pathlib import Path

RUN = Path(os.environ.get("CAVITY_RUN", Path(__file__).resolve().parents[2] / ".build/vision/V7"))
