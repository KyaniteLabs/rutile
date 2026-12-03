#![no_main]

//! Fuzz the clipboard-HTML → Markdown smart-paste converter.
//!
//! Invariants asserted on every input:
//! * `html_to_markdown` never panics (hostile clipboard content is untrusted).
//! * Output is bounded by `MAX_OUTPUT_BYTES`.
//! * The produced Markdown is *safe by construction*: it feeds the real
//!   renderer without panicking and the rendered HTML carries no `<script`, no
//!   `<iframe`, no executable URL in a link attribute, and no inline event
//!   handler. Literal scheme and handler names may appear in escaped text
//!   (see `inert_prose_containing_security_keywords_is_preserved`).

use rutile_core::{MAX_OUTPUT_BYTES, html_to_markdown, render_markdown};
use libfuzzer_sys::fuzz_target;

fuzz_target!(|input: &[u8]| {
    let Ok(html) = std::str::from_utf8(input) else {
        return;
    };
    let Ok(markdown) = html_to_markdown(html) else {
        return;
    };

    assert!(
        markdown.len() <= MAX_OUTPUT_BYTES,
        "markdown output exceeded its byte cap"
    );

    let lower = markdown.to_ascii_lowercase();
    assert!(!lower.contains("<script"), "markdown leaked a <script tag");
    assert!(!lower.contains("<iframe"), "markdown leaked an <iframe tag");

    // Literal scheme and handler names are valid prose. Check the renderer's
    // quoted attributes, where an executable target or handler would appear.
    let Ok(rendered) = render_markdown(&markdown, rutile_types::Revision::new(1)) else {
        return;
    };
    let body = rendered.body.to_ascii_lowercase();
    assert!(
        !body.contains("<script"),
        "rendered body leaked a script element"
    );
    assert!(
        !body.contains("<iframe"),
        "rendered body leaked an iframe element"
    );
    assert!(
        !body.contains("data-rutile-url=\"javascript:")
            && !body.contains("data-rutile-url=\"vbscript:")
            && !body.contains("data-rutile-url=\"data:"),
        "rendered body leaked an executable link target"
    );
    assert!(
        !body.contains(" onerror=\"")
            && !body.contains(" onload=\"")
            && !body.contains(" onclick=\"")
            && !body.contains(" onmouseover=\""),
        "rendered body leaked an event-handler attribute"
    );
});
