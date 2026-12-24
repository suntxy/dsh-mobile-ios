"""Small Python sample for syntax highlighting.

Supports triple-quoted docstrings and decorators.
"""
import json
import math
from dataclasses import dataclass, field
from typing import List, Optional

MAX_ITEMS = 200


@dataclass
class TaskItem:
    title: str
    done: bool = False
    priority: int = 3
    tags: List[str] = field(default_factory=list)


def summarize(items: List[TaskItem]) -> Optional[str]:
    """Return a compact summary or None when there is nothing to do."""
    if not items:
        return None
    pending = [t for t in items if not t.done]  # inline comment
    ratio = len(pending) / len(items)
    score = round(math.sqrt(ratio) * 100, 2)
    payload = {
        "total": len(items),
        "pending": len(pending),
        "score": score,
        "ok": score > 0x10,
    }
    return json.dumps(payload, ensure_ascii=False)


tasks = [
    TaskItem("write tests", priority=1, tags=["ios", "media"]),
    TaskItem("record demo", done=True),
]
print(summarize(tasks) or "nothing to do")
