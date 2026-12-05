<?php
declare(strict_types=1);

namespace OBDeep;

/** An error the client may see: HTTP status plus a stable machine-readable code. */
final class ApiError extends \RuntimeException
{
    public function __construct(public readonly int $status, public readonly string $error, public readonly ?int $retryAfter = null, public readonly array $extra = [])
    {
        parent::__construct($error);
    }
}
