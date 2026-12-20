class TodayError(Exception):
    """Failure with a redacted diagnostic safe to print."""


class SchemaError(TodayError):
    """Invalid wire JSON or a violation of the pinned wire schema."""


class SemanticError(TodayError):
    """Invalid relationships between otherwise schema-valid fields."""


class TransportError(TodayError):
    """A failed local HTTP request or invalid HTTP response."""


MAX_BODY = 65_536
