/// An edit to a webpage, not a person to insert into Android Contacts.
final _contactFormEdit = RegExp(
  r'^(?:(?:hey )?haley[ ,]+|please )*(?:add|create|build|insert) (?:a |the )?contact form'
  r'(?: (?:to|on|in) (?:my |the |this )?(?:web ?site|web ?page|site|page|web project))?'
  r'(?: please)?[.!?]*$',
  caseSensitive: false,
);
bool wantsWebsiteContactForm(String words) =>
    _contactFormEdit.hasMatch(words.trim().replaceAll(RegExp(r'\s+'), ' '));
