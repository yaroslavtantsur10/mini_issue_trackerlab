"""Read-only local category-card lookup using token-prefix scores."""

import json
import re
from dataclasses import dataclass
from pathlib import Path

from app.triage.schemas import Category

CARD_PATH = Path(__file__).resolve().parents[2] / "data" / "category_cards.json"
CARD_ORDER = ("C-ACCOUNT", "C-BACKEND", "C-FRONTEND", "C-OTHER")


@dataclass(frozen=True)
class CategoryCard:
    id: str
    category: Category
    text: str
    keywords: tuple[str, ...]


class CardRetriever:
    def __init__(self, cards_path: Path = CARD_PATH) -> None:
        records = json.loads(cards_path.read_text(encoding="utf-8-sig"))
        cards = {
            item["id"]: CategoryCard(
                id=item["id"],
                category=item["category"],
                text=item["text"],
                keywords=tuple(word.casefold() for word in item["keywords"]),
            )
            for item in records
        }
        if len(records) != len(CARD_ORDER) or set(cards) != set(CARD_ORDER):
            raise ValueError("Expected exactly the four category cards")
        self._cards = tuple(cards[card_id] for card_id in CARD_ORDER)

    def select(self, title: str, description: str) -> list[CategoryCard]:
        words = re.findall(r"[^\W_]+", f"{title} {description}".casefold())
        scored = [
            (sum(word.startswith(card.keywords) for word in words), card)
            for card in self._cards
        ]
        # Python's stable sort preserves CARD_ORDER for equal scores.
        scored.sort(key=lambda pair: pair[0], reverse=True)
        selected = [card for score, card in scored if score > 0][:2]
        return selected or [self._cards[-1]]
