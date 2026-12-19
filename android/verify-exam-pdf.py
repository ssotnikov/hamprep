"""Compare the local handbook with the SRR PDF (requires pypdf)."""
import argparse
import hashlib
import json
from pathlib import Path
import re

from pypdf import PdfReader


def compact(text):
    return re.sub(r"\s+", "", text)


def verify(pdf, handbook):
    html = handbook.read_text(encoding="utf-8")
    questions = json.loads(html.split('id="pdf-bank-data">', 1)[1].split("</script>", 1)[0])
    pages = [page.extract_text() for page in PdfReader(pdf).pages]
    text = compact(" ".join(re.sub(r"\s*\d+\s*$", "", page) for page in pages))
    pairs = re.findall(r"\[(\d+)\]\s*([abcd])\b", " ".join(pages[-4:]))
    keys = {int(number): "abcd".index(letter) for number, letter in pairs}
    numbers = set(range(1, 427))
    if len(pairs) != 426 or keys.keys() != numbers or [q["no"] for q in questions] != sorted(numbers):
        raise SystemExit("Unexpected edition or incomplete extraction")
    errors = []
    for q in questions:
        number = q["no"]
        answers = "".join(letter + ")" + option for letter, option in zip("abcd", q["options"], strict=True))
        if compact(f"Вопрос № {number}{q['stem']}{answers}") not in text:
            errors.append(f"{number}: wording or order")
        if keys[number] != q["correct"]:
            errors.append(f"{number}: answer key")
    if errors:
        raise SystemExit("\n".join(errors))
    print(hashlib.sha256(pdf.read_bytes()).hexdigest(), "426 questions, option orders and keys verified")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pdf", type=Path)
    parser.add_argument("--handbook", type=Path, default=Path(__file__).resolve().parents[1] / "html/hamprep.html")
    args = parser.parse_args()
    verify(args.pdf, args.handbook)
