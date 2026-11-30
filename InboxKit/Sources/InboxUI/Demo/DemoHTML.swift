import Foundation

/// The demo's formatted mail: a designed newsletter with a remote picture, an attached (cid:)
/// logo and links, and a shipping notice that is HTML only (no text part), shaped like real
/// marketing mail (Outlook's conditional head, a hidden preheader padded with invisible
/// characters, table layout, a tracking pixel). Both go through the same 'Message.html' the
/// live service fills.
enum DemoHTML {
    static let parcelpath = #"""
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
<html xmlns="http://www.w3.org/1999/xhtml"><head>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8"><meta name="viewport" content="width=device-width">
<title>Parcelpath</title>
<!--[if gte mso 9]><xml><o:OfficeDocumentSettings><o:AllowPNG/><o:PixelsPerInch>96</o:PixelsPerInch></o:OfficeDocumentSettings></xml><![endif]-->
<style type="text/css">body{margin:0;padding:0} .btn a{color:#ffffff !important} @media only screen and (max-width:600px){.card{width:100% !important}}</style>
</head>
<body style="-ms-text-size-adjust:100%;-webkit-text-size-adjust:100%;margin:0;padding:0;background-color:#eef1ec;">
<div style="display:none;font-size:1px;color:#eef1ec;line-height:1px;max-height:0;max-width:0;opacity:0;overflow:hidden;mso-hide:all;">Your Pinecone Books order is on its way&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;&nbsp;&#847;&zwnj;</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" bgcolor="#eef1ec"><tr><td align="center" style="padding:24px 12px;">
<table role="presentation" class="card" width="560" cellpadding="0" cellspacing="0" border="0" style="width:560px;max-width:560px;background-color:#ffffff;border-radius:12px;">
<tr><td style="padding:28px 32px 6px;font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:13px;font-weight:600;letter-spacing:0.08em;color:#2f6b4f;">PARCELPATH</td></tr>
<tr><td style="padding:0 32px;font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:24px;line-height:31px;font-weight:700;color:#1d1d1f;">Your Pinecone Books order has shipped</td></tr>
<tr><td style="padding:12px 32px 8px;font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:16px;line-height:24px;color:#3a3a3c;">It should arrive <b>Friday,&nbsp;5&nbsp;December</b>. We&rsquo;ll let you know when it&rsquo;s out for delivery &mdash; there&rsquo;s nothing you need to do.</td></tr>
<tr><td style="padding:12px 32px 4px;"><table role="presentation" class="btn" cellpadding="0" cellspacing="0" border="0"><tr><td bgcolor="#2f6b4f" style="border-radius:8px;"><a href="https://parcelpath.example/track/PP-4471-0921?utm_source=email&amp;utm_medium=shipped" style="display:inline-block;padding:12px 22px;font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:15px;font-weight:600;color:#ffffff;text-decoration:none;">Track your parcel</a></td></tr></table></td></tr>
<tr><td style="padding:24px 32px 8px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:15px;line-height:22px;color:#3a3a3c;border-top:1px solid #e5e5ea;">
<tr><td style="padding:12px 0 4px;color:#86868b;">Order</td><td align="right" style="padding:12px 0 4px;">PB&#8209;20931</td></tr>
<tr><td style="padding:4px 0;color:#86868b;">Carrier</td><td align="right" style="padding:4px 0;">Parcelpath Standard</td></tr>
<tr><td style="padding:4px 0 12px;color:#86868b;">Items</td><td align="right" style="padding:4px 0 12px;">2 books &times; &pound;8.99</td></tr>
</table></td></tr>
<tr><td style="padding:16px 32px 28px;font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:13px;line-height:19px;color:#86868b;">Questions? Write to <a href="mailto:help@parcelpath.example?subject=Order%20PB-20931" style="color:#2f6b4f;">help@parcelpath.example</a>.<br>Parcelpath &middot; 12 Dock Road &middot; Harbourtown</td></tr>
</table></td></tr></table>
<img src="https://t.parcelpath.example/open.gif?u=8812" width="1" height="1" alt="" style="display:block;border:0;">
</body></html>
"""#

    static let newsletter = #"""
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Northwind Weekly</title>
<style>
  .wrap{width:600px;max-width:600px}
  h1{font-family:Georgia,'Times New Roman',serif;font-weight:normal}
  .rule{color:#c8c2b8;letter-spacing:-1px}
</style></head>
<body style="margin:0;padding:0;background:#f4efe6;">
<span style="display:none !important;visibility:hidden;opacity:0;height:0;width:0;">Three things we shipped, and one we didn't.&#8199;&#65279;&#847;&#8199;&#65279;&#847;&#8199;&#65279;&#847;&#8199;&#65279;&#847;</span>
<table width="100%" cellpadding="0" cellspacing="0" border="0" style="background:#f4efe6;"><tr><td align="center" style="padding:20px 0;">
<table class="wrap" width="600" cellpadding="0" cellspacing="0" border="0" style="background:#fffdf8;">
<tr><td style="padding:24px 32px 8px;"><img src="cid:logo@northwind.example" width="48" height="48" alt="Northwind" style="display:block;border:0;"></td></tr>
<tr><td style="padding:0 32px;"><h1 style="margin:8px 0 4px;font-size:30px;line-height:36px;color:#2b2a27;">This week in Northwind</h1>
<p style="margin:0;font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:15px;color:#7a7368;">Issue 48 &middot; Three things we shipped, and one we didn&#39;t.</p></td></tr>
<tr><td style="padding:20px 32px 0;"><img src="https://images.northwind.example/weekly/48/hero-autumn.jpg" width="536" height="240" alt="Autumn light over the Northwind studio" style="display:block;width:100%;max-width:536px;height:auto;border:0;border-radius:6px;"></td></tr>
<tr><td style="padding:20px 32px 0;font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:16px;line-height:25px;color:#2b2a27;">
<p style="margin:0 0 14px;">Hello from a rainy week at the studio. Here&rsquo;s what changed:</p>
<ul style="margin:0 0 14px;padding-left:22px;">
<li><b>Offline drafts.</b> Write on the train; it sends when you&rsquo;re back.</li>
<li><b>Faster search</b> across every account, with filters:
  <ul style="padding-left:18px;"><li>from:&nbsp;and&nbsp;to:</li><li>has:attachment</li></ul></li>
<li><b>Quieter notifications</b> for newsletters like this one.</li>
</ul>
<p style="margin:0 0 14px;">And the one we didn&rsquo;t ship: calendar sync. It needs another month &amp; we&rsquo;d rather get it right.</p>
<p style="margin:0 0 20px;"><a href="https://northwind.example/changelog/48?utm_source=weekly&amp;utm_medium=email" style="color:#a04a1c;font-weight:600;">Read the changelog</a></p>
</td></tr>
<tr><td class="rule" style="padding:0 32px;font-size:12px;line-height:12px;color:#c8c2b8;">━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━</td></tr>
<tr><td style="padding:16px 32px 28px;font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:13px;line-height:20px;color:#7a7368;">
You get this because you signed up at <a href="https://click.mailrelay.example/r/8812?dest=account" style="color:#7a7368;">northwind.example/account</a>.
Reply or write to <a href="mailto:weekly@northwind.example" style="color:#7a7368;">weekly@northwind.example</a>.<br>
Northwind Studio &middot; 4 Quay Street &middot; Harbourtown
</td></tr>
</table></td></tr></table>
<img src="https://open.mailrelay.example/o/8812.gif" width="1" height="1" alt="">
</body></html>
"""#

    /// The newsletter's own plain-text part, as senders write one beside their HTML.
    static let newsletterText = "This week in Northwind\nIssue 48: three things we shipped, and one we didn't.\n\n- Offline drafts. Write on the train; it sends when you're back.\n- Faster search across every account, with filters (from: and to:, has:attachment).\n- Quieter notifications for newsletters like this one.\n\nAnd the one we didn't ship: calendar sync. It needs another month & we'd rather get it right.\n\nRead the changelog: https://northwind.example/changelog/48"

    static let logo = MessageHTML.InlineImage(
        contentID: "<logo@northwind.example>", mime: "image/png",
        data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAADAAAAAwCAYAAABXAvmHAAAAhElEQVR42u3ZwRHAIAhEUSuyqHSbquKkBBUE1r8z3vfdBFojhJA//Xm/2Ve2eAqIRfEwiEf5IwjP4u6Qk+XNERHlTRGlAZHltxEZym8hSgMylV9ClAZkLD+FAAAAAAAAAAAAuBnAd5qhhpFSZCvBYuv29SLbabn7gMyFRuJGJnOlJKR4Bkx8Zp7QIKKdAAAAAElFTkSuQmCC") ?? Data())
}
