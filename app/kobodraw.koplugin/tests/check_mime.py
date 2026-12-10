"""Parses an e-mail message with Python's email package and prints what it
found as JSON, for tests/test_mail_mime.lua and the end-to-end check.

    python3 -I check_mime.py MESSAGE [--dump DIR] [NAME=EXPECTED_FILE ...]

For each NAME=EXPECTED_FILE the attachment called NAME must hold exactly the
bytes of EXPECTED_FILE; "same" in the output says whether it does. With
--dump every attachment is also written to DIR under its index (1, 2, ...).
"""

import json
import sys
from email import policy
from email.parser import BytesParser
from email.utils import parsedate_to_datetime, getaddresses


def main():
    path = sys.argv[1]
    args = sys.argv[2:]
    dump = None
    if args[:1] == ["--dump"]:
        dump, args = args[1], args[2:]
    expected = {}
    for arg in args:
        name, _, file_path = arg.partition("=")
        with open(file_path, "rb") as f:
            expected[name] = f.read()
    with open(path, "rb") as f:
        raw = f.read()

    lines = raw.split(b"\r\n")
    bare_lf = any(b"\n" in line or b"\r" in line for line in lines)
    longest = max(len(line) for line in lines)

    msg = BytesParser(policy=policy.default).parsebytes(raw)
    defects = []
    for part in msg.walk():
        defects.extend(type(d).__name__ for d in part.defects)

    body = msg.get_body(preferencelist=("plain",))
    attachments = []
    for part in msg.iter_attachments():
        data = part.get_payload(decode=True)
        name = part.get_filename()
        item = {
            "filename": name,
            "content_type": part.get_content_type(),
            "size": len(data),
            "disposition": part.get_content_disposition(),
        }
        if name in expected:
            item["same"] = data == expected[name]
        attachments.append(item)
        if dump:
            with open("%s/%d" % (dump, len(attachments)), "wb") as f:
                f.write(data)

    out = {
        "subject": str(msg["Subject"]),
        "from": str(msg["From"]),
        "to": [addr for _, addr in getaddresses([str(msg["To"])])],
        "date": parsedate_to_datetime(str(msg["Date"])).isoformat(),
        "message_id": str(msg["Message-ID"]),
        "mime_version": str(msg["MIME-Version"]),
        "content_type": msg.get_content_type(),
        "body": body.get_content() if body is not None else None,
        "attachments": attachments,
        "defects": defects,
        "bare_lf": bare_lf,
        "longest_line": longest,
        "ends_crlf": raw.endswith(b"\r\n"),
    }
    print(json.dumps(out))


if __name__ == "__main__":
    main()
