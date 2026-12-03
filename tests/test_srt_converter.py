# SPDX-FileCopyrightText: Copyright (C) 2026 LDDC contributors
# SPDX-License-Identifier: GPL-3.0-only

import pytest

from LDDC.core.converter.srt import srt_converter
from LDDC.core.parser.lrc import lrc2mdata


@pytest.mark.parametrize(("duration", "end_timestamp"), [(None, "00:00:06,000"), (7, "00:00:07,000")])
def test_srt_exports_last_lrc_line_without_end_timestamp(duration: int | None, end_timestamp: str) -> None:
    _, lyrics = lrc2mdata("[00:01.000]First line\n[00:03.000]Last line\n")

    result = srt_converter(lyrics, {}, ["orig"], duration)

    assert result == (
        "1\n00:00:01,000 --> 00:00:03,000\nFirst line\n\n"
        f"2\n00:00:03,000 --> {end_timestamp}\nLast line\n\n"
    )
