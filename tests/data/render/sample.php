<?php
// line
# also a line
/* block */
function hello(string $name): string {
    return "Hello, $name!" . ' bye';
}
echo hello('you');
