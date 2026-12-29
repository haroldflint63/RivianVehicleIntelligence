"""A printable health report. Every figure comes from the same code the dashboard uses."""

from collections.abc import Callable
from datetime import UTC, datetime

from fpdf import FPDF
from fpdf.enums import XPos, YPos

from .copilot import offline_answer, vehicle_status
from .drive import Drive
from .insights import SYSTEMS, at_time, insights, model_report
from .telemetry import SIGNALS, energy_use, series

INK, SOFT, LINE = (25, 28, 26), (89, 96, 92), (218, 221, 216)
GREEN, AMBER, RED = (38, 122, 101), (176, 110, 0), (190, 40, 35)
BLUE, ORANGE = (37, 125, 224), (217, 84, 26)


def _clock(t: int) -> str:
    return f"{t // 60}:{t % 60:02d}"


class _Report(FPDF):
    def footer(self) -> None:
        self.set_y(-14)
        self.set_font("helvetica", size=8)
        self.set_text_color(*SOFT)
        self.cell(0, 5, "Simulated vehicle data. Independent project, not affiliated with Rivian.")
        self.cell(0, 5, f"Page {self.page_no()}", align="R")

    def heading(self, text: str) -> None:
        self.ln(5)
        self.set_font("helvetica", "B", 13)
        self.set_text_color(*INK)
        self.cell(0, 8, text, new_x=XPos.LMARGIN, new_y=YPos.NEXT)

    def body(self, text: str, soft: bool = False) -> None:
        self.set_font("helvetica", size=10)
        self.set_text_color(*(SOFT if soft else INK))
        clean = text.encode("latin-1", "replace").decode("latin-1")
        self.multi_cell(0, 5.2, clean, new_x=XPos.LMARGIN, new_y=YPos.NEXT)

    def rows(self, rows: list[tuple[str, ...]], widths: tuple[int, ...]) -> None:
        self.set_draw_color(*LINE)
        for i, row in enumerate(rows):
            self.set_font("helvetica", "B" if i == 0 else "", 9.5)
            self.set_text_color(*(SOFT if i == 0 else INK))
            for text, w in zip(row, widths, strict=True):
                self.cell(w, 7, text.encode("latin-1", "replace").decode("latin-1"), border="B")
            self.ln()

    def chart(
        self, title: str, unit: str, lines: list[tuple[str, tuple[int, int, int], list[float]]]
    ) -> None:
        """A small line chart drawn as vectors, so it stays sharp when printed."""
        height, left = 38.0, 14.0
        if self.get_y() + height + 16 > self.h - 18:
            self.add_page()
        self.set_font("helvetica", "B", 10)
        self.set_text_color(*INK)
        self.cell(self.get_string_width(title) + 6, 6, title)
        self.set_font("helvetica", size=9)
        for name, color, _ in lines:
            self.set_text_color(*color)
            self.cell(self.get_string_width(name) + 5, 6, name)
        self.ln(8)
        x0, y0, width = self.l_margin + left, self.get_y(), self.epw - left
        values = [v for _, _, ys in lines for v in ys]
        lo, hi = min(values), max(values)
        pad = max((hi - lo) * 0.1, 1.0)
        lo, hi = lo - pad, hi + pad
        self.set_line_width(0.15)
        self.set_draw_color(*LINE)
        self.set_font("helvetica", size=8)
        self.set_text_color(*SOFT)
        for k in range(4):
            y = y0 + height * k / 3
            self.line(x0, y, x0 + width, y)
            self.set_xy(self.l_margin, y - 2)
            self.cell(left - 2, 4, f"{hi - (hi - lo) * k / 3:.0f} {unit}", align="R")
        self.set_line_width(0.4)
        for _, color, ys in lines:
            self.set_draw_color(*color)
            points = [
                (x0 + width * i / (len(ys) - 1), y0 + height * (1 - (v - lo) / (hi - lo)))
                for i, v in enumerate(ys)
            ]
            self.polyline(points)
        self.set_xy(self.l_margin, y0 + height + 4)


def build_report(drive: Drive, t: int, load: Callable[[str, int], Drive]) -> bytes:
    t = min(max(t, 60), len(drive.readings) - 1)
    status = vehicle_status(drive, t)
    found = insights(drive)
    i = at_time(found, t)
    events = [e for e in drive.events if e.t <= t]

    pdf = _Report(format="letter")
    pdf.set_title("Vehicle health report")
    pdf.set_margins(18, 16, 18)
    pdf.set_auto_page_break(True, 18)
    pdf.add_page()
    pdf.set_font("helvetica", "B", 20)
    pdf.set_text_color(*INK)
    pdf.cell(0, 10, "Vehicle health report", new_x=XPos.LMARGIN, new_y=YPos.NEXT)
    pdf.body(
        f"{drive.scenario.name}, drive number {drive.seed}, first {_clock(t)} of driving. "
        f"Created {datetime.now(UTC):%Y-%m-%d %H:%M} UTC.",
        soft=True,
    )

    pdf.heading("Summary")
    if i is not None:
        score = found["health"][i]
        color = GREEN if score >= 80 else AMBER if score >= 50 else RED
        pdf.set_font("helvetica", "B", 26)
        pdf.set_text_color(*color)
        pdf.cell(0, 12, f"{score} / 100", new_x=XPos.LMARGIN, new_y=YPos.NEXT)
    pdf.body(offline_answer(drive, t))

    pdf.heading("Systems")
    rows: list[tuple[str, ...]] = [("System", "Health", "Alarm margin used", "Alarm risk, 60 s")]
    for s in found["systems"].values():
        if i is None:
            continue
        confirmed = s["alarm_t"] is not None and s["alarm_t"] <= t
        risk = s["risk"].get("60", [None] * (i + 1))[i]
        rows.append(
            (
                s["name"],
                f"{s['health'][i]} / 100",
                f"{s['margin'][i]:.0%}" if s["margin"] else "Not measured",
                "Alarm active" if confirmed else "No forecast" if risk is None else f"{risk:.0%}",
            )
        )
    pdf.rows(rows, (52, 32, 48, 48))

    pdf.heading("Alerts")
    if not events:
        pdf.body("None. Every monitored system matched what this drive should produce.")
    for e in events:
        pdf.set_font("helvetica", "B", 10)
        pdf.set_text_color(*(RED if e.severity == "critical" else AMBER))
        pdf.cell(0, 6, f"{_clock(e.t)}  {e.title}", new_x=XPos.LMARGIN, new_y=YPos.NEXT)
        pdf.body(f"{e.detail} {e.action}")
        pdf.ln(1)

    pdf.heading("Energy")
    usual = energy_use(load("normal", 1))
    here = energy_use(drive, t)
    pdf.body(
        f"This drive used {here:.0f} Wh per mile, against {usual:.0f} on the reference healthy "
        f"commute. Charge is {status['charge_percent']}%, about {status['range_miles']} miles. "
        f"The pack is at {drive.readings[t].voltage_v:.0f} volts and "
        f"{status['battery_temp_f']} °F."
    )

    pdf.heading("Readings")
    step = max(1, t // 240)

    def line(signal: str) -> list[float]:
        return series(drive, signal, 0, t, step)

    pdf.chart(
        "Motor temperature", "°F",
        [("Expected", BLUE, line("motor_expected")), ("Measured", ORANGE, line("motor_temp"))],
    )  # fmt: skip
    pdf.chart(
        "Tire pressure", "psi",
        [(SIGNALS[k].label.removesuffix(" tire"), c, line(k)) for k, c in
         zip(("tire_fl", "tire_fr", "tire_rl", "tire_rr"),
             (BLUE, ORANGE, GREEN, SOFT), strict=True)],
    )  # fmt: skip
    pdf.chart("Battery voltage", "V", [("Pack", BLUE, line("voltage"))])

    pdf.heading("Where this comes from")
    n = model_report()["drives"]
    source = (
        "a telemetry file supplied by the user" if drive.scenario.id == "upload"
        else "a physics simulator, not a real vehicle"
    )  # fmt: skip
    pdf.body(
        f"Readings come from {source}. Alerts come from deterministic physics checks. Risk "
        f"figures come from models trained on {n['train']:,} simulated drives and scored on "
        f"{n['test']:,} others. They estimate whether an alarm is likely soon and are not a "
        "diagnosis. None of this has been validated on a real truck. Systems covered: "
        + ", ".join(s.name.lower() for s in SYSTEMS.values())
        + " and the motor temperature sensor."
    )
    return bytes(pdf.output())
