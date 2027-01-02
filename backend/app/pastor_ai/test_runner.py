"""Keep DRF throttle counters from leaking between tests."""

from django.core.cache import caches
from django.test import SimpleTestCase
from django.test.runner import DiscoverRunner


def clear_all_caches() -> None:
    for cache in caches.all():
        cache.clear()


class CacheClearingDiscoverRunner(DiscoverRunner):
    """Clear every cache before each test so AnonRateThrottle starts empty."""

    def setup_test_environment(self, **kwargs):
        super().setup_test_environment(**kwargs)
        original = SimpleTestCase._pre_setup.__func__

        def _pre_setup(cls):
            original(cls)
            clear_all_caches()

        SimpleTestCase._pre_setup = classmethod(_pre_setup)
        self._original_pre_setup = original

    def teardown_test_environment(self, **kwargs):
        if hasattr(self, "_original_pre_setup"):
            SimpleTestCase._pre_setup = classmethod(self._original_pre_setup)
        super().teardown_test_environment(**kwargs)
