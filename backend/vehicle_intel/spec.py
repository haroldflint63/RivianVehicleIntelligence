"""Vehicle parameters.

The defaults describe a large electric pickup in the class of a 2022 Rivian R1T
(Large pack, 314 mi EPA range). Mass and range are published figures. Everything
marked "assumed" is an engineering estimate, chosen so that steady 60 mph driving
reproduces the published range (see tests/test_physics.py). None of it is Rivian data.
"""

from dataclasses import dataclass


@dataclass(frozen=True)
class VehicleSpec:
    mass_kg: float = 3242.0  # published curb weight, about 7,148 lb
    epa_range_mi: float = 314.0  # published
    usable_kwh: float = 129.0  # approximate usable energy, Large pack
    cd_a_m2: float = 1.0  # assumed drag area
    crr: float = 0.011  # assumed rolling resistance, all-terrain-leaning tires
    drive_efficiency: float = 0.88  # assumed battery-to-wheel
    regen_efficiency: float = 0.65  # assumed wheel-to-battery
    max_regen_w: float = 200_000.0  # assumed
    base_aux_w: float = 500.0  # assumed electronics load

    # Battery electrical model (assumed)
    ocv_empty_v: float = 330.0
    ocv_full_v: float = 400.0
    pack_resistance_ohm: float = 0.045

    # Lumped motor thermal model (assumed)
    motor_heat_capacity_j_per_k: float = 40_000.0
    motor_cooling_w_per_k: float = 80.0
    motor_loss_fraction: float = 0.09
    motor_limit_c: float = 130.0  # assumed power-derate temperature

    tire_pressure_psi: float = 48.0


R1T_LIKE = VehicleSpec()
