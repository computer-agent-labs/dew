import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('guard', Path(__file__).with_name('perf-resource-guard.py'))
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


class ResourceLimits(unittest.TestCase):
    def setUp(self):
        self.host = dict(physical_bytes=48 * guard.GIB, pressure_level=1, swap_used_bytes=0)
        self.owned = dict(process_count=3, rss_kib=1024, physical_footprint_bytes=1024)

    def reason(self, **kwargs):
        return guard.pressure_reason(self.host, self.owned, 0, kwargs.get('elapsed', 1), 1800)

    def test_normal(self):
        self.assertIsNone(self.reason())

    def test_pressure(self):
        for value in (2, 4):
            self.host['pressure_level'] = value
            self.assertEqual(self.reason(), 'host_memory_pressure')

    def test_unknown_telemetry(self):
        self.host['pressure_level'] = 3
        self.assertEqual(self.reason(), 'telemetry_unavailable')

    def test_swap_growth(self):
        self.host['swap_used_bytes'] = guard.GIB
        self.assertEqual(self.reason(), 'host_swap_growth_1gib')

    def test_footprint(self):
        self.owned['physical_footprint_bytes'] = 16 * guard.GIB
        self.assertEqual(self.reason(), 'owned_footprint_limit')

    def test_rss_without_footprint(self):
        self.owned.update(physical_footprint_bytes=None, rss_kib=24 * guard.GIB // 1024)
        self.assertEqual(self.reason(), 'owned_rss_limit')

    def test_smaller_host(self):
        self.host['physical_bytes'] = 12 * guard.GIB
        self.owned['physical_footprint_bytes'] = 4 * guard.GIB
        self.assertEqual(self.reason(), 'owned_footprint_limit')

    def test_no_process_telemetry(self):
        self.owned['process_count'] = 0
        self.assertEqual(self.reason(), 'owned_memory_unavailable')

    def test_deadline(self):
        self.assertEqual(self.reason(elapsed=1800), 'wall_time_limit')

    def test_swap_parser(self):
        self.assertEqual(guard.parse_swap('total = 2048.00M used = 1024.00M free = 1024.00M'), guard.GIB)
        with self.assertRaises(ValueError): guard.parse_swap('unknown')


if __name__ == '__main__':
    unittest.main()
