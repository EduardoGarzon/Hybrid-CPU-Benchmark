# =============================================================================
# capabilities.sh — gerado automaticamente por check_dependencies.sh
# Gerado em: 2026-06-01 14:27:19
# NÃO EDITE MANUALMENTE. Re-rode check_dependencies.sh para regenerar.
# =============================================================================

# --- perf ---
HAS_PERF=1
PERF_VERSION="perf version 6.17.13"

# --- turbostat ---
TURBOSTAT_SUDO=""
TURBOSTAT_HAS_TEMP=1
TURBOSTAT_HAS_CORETMP=1

# --- Temperatura fallback ---
THERMAL_SYS_AVAILABLE=1

# --- RAPL (energia) ---
RAPL_METHOD="powercap"
POWERCAP_PKG="/sys/class/powercap/intel-rapl/intel-rapl:0/energy_uj"
POWERCAP_CORES="/sys/class/powercap/intel-rapl/intel-rapl:0/intel-rapl:0:0/energy_uj"
POWERCAP_PKG_MAX="/sys/class/powercap/intel-rapl/intel-rapl:0/max_energy_range_uj"
POWERCAP_CORES_MAX="/sys/class/powercap/intel-rapl/intel-rapl:0/intel-rapl:0:0/max_energy_range_uj"

# --- Aquecimento ---
STRESS_CMD="stress"

# --- Governor ---
GOVERNOR_CURRENT="powersave"
GOVERNOR_AVAILABLE="performance powersave"

# --- Hyperthreading ---
HT_STATUS="DESABILITADO"

# --- Sistema ---
CPU_MODEL="Intel(R) Core(TM) i9-14900K"
PHYS_CORES="24"
LOG_CPUS="24"
KERNEL_VERSION="6.17.0-23-generic"
RAM_GB="125.5"
