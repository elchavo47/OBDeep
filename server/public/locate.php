<?php
declare(strict_types=1);

// Finds the private OBDeep folder (src/, config/, data/). It should live OUTSIDE the web root, e.g.
// /home/user/obdeep next to /home/user/public_html. OBDEEP_HOME overrides the search.
foreach (array_filter([getenv('OBDEEP_HOME') ?: null, dirname(__DIR__) . '/obdeep', dirname(__DIR__, 2) . '/obdeep', dirname(__DIR__)]) as $candidate) {
    if (is_file($candidate . '/src/bootstrap.php')) {
        return $candidate;
    }
}
http_response_code(500);
exit('OBDeep private folder not found');
