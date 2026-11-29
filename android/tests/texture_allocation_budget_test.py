"""Compatibility entry point; real pool implementation is never copied into test stubs."""
from texture_pool_integration_test import main
if __name__ == '__main__':
    raise SystemExit(main())
