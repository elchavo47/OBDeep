<?php
declare(strict_types=1);

// Finds the private OBDeep folder (src/, config/, data/): private/ next to this file (shared hosting without
// access outside the site folder), else an obdeep/ folder outside the web root. OBDEEP_HOME overrides the search.
foreach (array_filter([getenv('OBDEEP_HOME') ?: null, __DIR__ . '/private', dirname(__DIR__) . '/obdeep', dirname(__DIR__, 2) . '/obdeep', dirname(__DIR__)]) as $candidate) {
    if (is_file($candidate . '/src/bootstrap.php')) {
        return $candidate;
    }
}
http_response_code(500);
exit('OBDeep private folder not found');
