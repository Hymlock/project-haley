/// Haley's built-in skill book: one entry per function Haley offers, so she starts out
/// knowing how to do each one instead of working it out by trial and error.
///
/// Pure Dart on purpose (no Flutter imports): `dart run tool/print_skill_book.dart` prints the
/// sweep table, and the host test checks every entry against the real tool list.
///
/// How an entry is used:
/// - [HaleySkillBook.match] finds the skill for what the owner said.
/// - `tool` skills give the offline planner a one-line recipe ([HaleySkillBook.hintFor]) made of
///   real goal-loop actions, so it starts with the right first step.
/// - `direct` skills name the existing Jarvis or Haley route that already does the job; they need
///   no planning.
/// - `screen` skills run through screen control (the owner's accessibility switch).
/// - Entries marked [SkillStatus.notBuilt] are promised functions that do not exist yet. They are
///   listed so nothing is forgotten and so Haley can say so plainly instead of guessing.
///
/// Recipes never contain file names, addresses, values or other owner data: only steps and slots.
library;

import 'haley_form_intent.dart';
import 'haley_camera_flash_words.dart';
import 'haley_spirit_level_words.dart';
import 'haley_route_choice.dart';
import 'haley_phone_night_light.dart';
import 'haley_document_intent.dart';
import 'haley_media_sleep_words.dart';
import 'haley_visible_screen_words.dart';

enum SkillRoute { tool, direct, screen }

enum SkillStatus {
  /// Wired end to end in this source.
  ready,

  /// Wired, but still owed a run on the phone.
  needsDeviceTest,

  /// Exists only partly; see [HaleySkill.gap].
  partial,

  /// Promised, not built.
  notBuilt,
}

class HaleySkill {
  const HaleySkill({
    required this.id,
    required this.area,
    required this.title,
    required this.say,
    required this.cues,
    this.screenCues = const [],
    required this.route,
    this.actions = const [],
    this.recipe = '',
    this.via = '',
    this.needs = '',
    this.offline = true,
    this.confirm = false,
    this.status = SkillStatus.needsDeviceTest,
    this.gap = '',
    this.accepts = const [],
    this.offer = '',
  });

  final String id;
  final String area;
  final String title;

  /// Example ways the owner asks for it.
  final List<String> say;

  /// Word groups that identify it: every word of at least one group must be in the request.
  final List<String> cues;
  final List<String> screenCues;
  final SkillRoute route;

  /// Goal-loop actions the recipe uses, in order (tool and screen routes).
  final List<String> actions;

  /// One line for the planner: the steps, with named slots for what the owner said.
  final String recipe;

  /// The existing route for direct skills (intent, intercept or screen name).
  final String via;

  /// The owner switch or Android permission it depends on; empty when none.
  final String needs;
  final bool offline;

  /// True when the last step waits for the owner's yes (save, send, delete, run).
  final bool confirm;
  final SkillStatus status;

  /// What is missing, for partial and notBuilt entries.
  final String gap;

  /// What it can be handed with no words (haley_captures.dart): a SharedKind by name, with what must
  /// have been found in it ("picture:date"). [offer] is its button then.
  final List<String> accepts;
  final String offer;
}

class HaleySkillBook {
  HaleySkillBook._();

  /// Choice declarations for existing answerers. Runtime choices retain their
  /// own resolution and confirmation paths.
  static final Map<String, List<HaleyChoiceArgument>> choices =
      Map.unmodifiable(<String, List<HaleyChoiceArgument>>{
    'phone.learned_meaning': List.unmodifiable([
      for (final entry in haleyMeaningDestinations.entries)
        HaleyChoiceArgument.fixed(
          entry.key.replaceAll(' ', '_'),
          List.unmodifiable(entry.value.values.map((option) => option.id)),
        ),
    ]),
    'phone.open_app': const [
      HaleyChoiceArgument.dynamic('app', HaleyChoiceSource.installedApps),
    ],
    'phone.shortcut': const [
      HaleyChoiceArgument.dynamic('shortcut', HaleyChoiceSource.pinnedShortcuts),
    ],
    'phone.messages': const [
      HaleyChoiceArgument.dynamic('recipient', HaleyChoiceSource.contacts),
      HaleyChoiceArgument.dynamic('number', HaleyChoiceSource.exactContactEndpoints),
    ],
    'doc.open': const [
      HaleyChoiceArgument.dynamic('document', HaleyChoiceSource.approvedDocuments),
    ],
    'doc.folder_ops': const [
      HaleyChoiceArgument.dynamic('destination', HaleyChoiceSource.approvedFolder),
    ],
    'plan.alarm': const [
      HaleyChoiceArgument.dynamic('handler', HaleyChoiceSource.androidResolver),
    ],
    'talk.voice': const [
      HaleyChoiceArgument.dynamic('voice', HaleyChoiceSource.voiceCatalog),
    ],
  });

  static const folder = 'approved folder';
  static const screenControl = 'Haley Screen Control (accessibility)';
  static const online = 'Online features switch';

  static const all = <HaleySkill>[
    HaleySkill(
      id: 'files.export', area: 'Files', title: 'Export everything',
      say: ['export everything', 'export all my files'],
      cues: ['export everything', 'export all files'],
      route: SkillRoute.direct, via: 'Files copies private outputs and code into dated Exports folders. Personal records require separate consent.',
    ),
    HaleySkill(
      id: 'export.personal', area: 'Files', title: 'Export my personal data',
      say: ['export my personal data', 'export my encrypted data'],
      cues: ['export my personal data', 'export my encrypted data', 'export my memories'],
      route: SkillRoute.direct, via: 'Says the copies will be readable and waits for a yes; passwords, keys, tokens and sign-ins are never exported',
    ),
    HaleySkill(id:'files.access',area:'Files',title:'Check file access',say:['what file access do you have'],cues:['what file access'],route:SkillRoute.tool,actions:['files'],recipe:'files with op access.'),
    HaleySkill(id: 'files.browse', area: 'Files', title: 'Browse in shared storage',
      say: ["show my downloads"], cues: ["show my downloads"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op browse and the owner-selected path and destination.',),
    HaleySkill(id: 'files.list', area: 'Files', title: 'List in shared storage',
      say: ["list my DCIM folder", "what is in my downloads"], cues: ["list my DCIM folder", "what is in my", "what's in my"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op list and the owner-selected path and destination.',),
    HaleySkill(id: 'files.stat', area: 'Files', title: 'Stat in shared storage',
      say: ["show properties for report.pdf", "details of that file"], cues: ["show properties for", "details of", "properties of"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op stat and the owner-selected path and destination.',),
    HaleySkill(id: 'files.search', area: 'Files', title: 'Search in shared storage',
      say: ["find the PDF about taxes", "find big files", "find files from yesterday"], cues: ["find the PDF about taxes", "find big files", "files from yesterday", "latest files"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op search and the owner-selected path and destination.',),
    HaleySkill(id: 'files.storage', area: 'Files', title: 'Storage in shared storage',
      say: ["how much space are my songs using"], cues: ["how much space are my songs using"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op storage and the owner-selected path and destination.',),
    HaleySkill(id: 'files.archive', area: 'Files', title: 'Archive in shared storage',
      say: ["list the contents of an archive"], cues: ["list the contents of an archive"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op archive and the owner-selected path and destination.',),
    HaleySkill(id: 'files.zip', area: 'Files', title: 'Zip in shared storage',
      say: ["zip my Code folder"], cues: ["zip my Code folder"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op zip and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.unzip', area: 'Files', title: 'Unzip in shared storage',
      say: ["extract an archive into Documents"], cues: ["extract an archive into Documents"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op unzip and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.copy', area: 'Files', title: 'Copy in shared storage',
      say: ["copy the latest two recordings to Downloads", "copy report.pdf to Documents"], cues: ["copy the latest two recordings to Downloads", "copy to"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op copy and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.move', area: 'Files', title: 'Move in shared storage',
      say: ["move the last three pictures to Documents", "move report.pdf to Documents", ], cues: ["move the last three pictures to Documents", "move pdf to"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op move and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.rename', area: 'Files', title: 'Rename in shared storage',
      say: ["rename report.pdf to taxes"], cues: ["rename a file in Downloads", "rename pdf to"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op rename and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.mkdir', area: 'Files', title: 'Mkdir in shared storage',
      say: ["create a folder in Downloads"], cues: ["create a folder in Downloads"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op mkdir and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.trash', area: 'Files', title: 'Trash in shared storage',
      say: ["delete report.pdf", "put that file in the trash", "throw away notes.txt"], cues: ["move a downloaded file to Haley's trash", "delete pdf", "in trash", "throw away"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op trash and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.restore', area: 'Files', title: 'Restore in shared storage',
      say: ["restore that file", "bring back report.pdf"], cues: ["restore a file from Haley's trash", "restore file", "bring back", "undelete"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op restore and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.deleteForever', area: 'Files', title: 'DeleteForever in shared storage',
      say: ["permanently delete a file in Haley's trash", 'permanently delete notes.txt', 'delete notes.txt forever'], cues: ['permanently delete', 'forever'], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op deleteForever and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.undo', area: 'Files', title: 'Undo in shared storage',
      say: ["undo that file move"], cues: ["undo that file move"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op undo and the owner-selected path and destination.', confirm:true,),
    HaleySkill(id: 'files.open', area: 'Files', title: 'Open in shared storage',
      say: ["open report.pdf with another app"], cues: ["open a downloaded file with another app", "another app"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op open and the owner-selected path and destination.',),
    HaleySkill(id: 'files.share', area: 'Files', title: 'Share in shared storage',
      say: ["share report.pdf", "share that file"], cues: ["share a file from Downloads", "share file", "share pdf"], route: SkillRoute.tool, actions: ['files'],
      recipe: 'files with op share and the owner-selected path and destination.',),
    // ---- Documents and Office -------------------------------------------------------------
    HaleySkill(
      id: 'doc.list', area: 'Documents', title: 'List my documents',
      say: ['what files do I have', 'list my documents', 'show the files in my folder'],
      cues: ['list documents', 'list files', 'what files', 'what documents', 'show files', 'which files'],
      route: SkillRoute.tool, actions: ['folder_list', 'doc_list'],
      recipe: 'folder_list (every file and subfolder, sorted, with a count), then done and read the summary back.',
      needs: folder,
    ),
    HaleySkill(
      id: 'doc.open', area: 'Documents', title: 'Open a document by name',
      say: ['open the budget spreadsheet', 'load the test workbook'],
      cues: ['open spreadsheet', 'open workbook', 'open document', 'open file', 'open presentation', 'open pdf', 'load workbook', 'load spreadsheet', 'open excel', 'open word'],
      route: SkillRoute.tool, actions: ['doc_open'],
      recipe: 'doc_open {"name": <name the owner said>}. If it fails, doc_list and ask which file; never invent a name.',
      needs: folder,
    ),
    HaleySkill(
      id: 'doc.choose_resume', area: 'Documents', title: 'Choose a résumé to open',
      say: ['open my résumé', 'show my CV'], cues: ['open my resume', 'show my cv'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'HaleyAppControl opens Documents or hands off from the unlocked wake card. The owner chooses the exact file; no app search, invented name or automatic file access.',
      gap: 'Android document selection from this command remains to be checked on phone.',
    ),
    HaleySkill(
      id: 'doc.find_current', area: 'Documents', title: 'Find words in the open document',
      say: ['find the word invoice in this document', 'find invoice in this PDF from page 13 to 20'],
      cues: ['find the word in this document', 'find in this pdf', 'find in this page'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'Search the exact open document locally and report the page scope. Not global file search.',
      gap: 'Verify offline OCR and partial page ranges in Android.',
    ),
    HaleySkill(
      id: 'doc.pdf_page', area: 'Documents', title: 'Go to a PDF page',
      say: ['go to page 5', 'turn to page 2 in this PDF'],
      cues: ['go to page', 'turn to page', 'jump to page'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'Turn to an exact page in the current PDF on app or wake.',
      gap: 'Verify the exact selected page on an Android handset.',
    ),
    HaleySkill(
      id: 'doc.read', area: 'Documents', title: 'Read or summarize a document',
      say: ['read this document', 'what does the pdf say', 'summarize this file'],
      cues: ['read document', 'read pdf', 'read file', 'read page', 'summarize document', 'summarize file', 'summarize pdf', 'what say document', 'what say pdf'],
      route: SkillRoute.tool, actions: ['doc_open', 'doc_read'],
      recipe: 'doc_open if none is open, doc_read, then done and answer from TEXT.',
      needs: folder,
    ),
    HaleySkill(
      id: 'sheet.set_cell', area: 'Documents', title: 'Change a spreadsheet cell',
      say: ['set cell B7 to 125', 'change cell C3 to 40 in the budget workbook'],
      cues: ['set cell', 'change cell', 'update cell', 'edit cell', 'set to spreadsheet', 'change spreadsheet', 'edit spreadsheet', 'update spreadsheet', 'edit workbook', 'change workbook'],
      route: SkillRoute.tool, actions: ['doc_open', 'doc_set_cell', 'doc_save'],
      recipe: 'doc_open the workbook if not open, doc_set_cell {"cell","value"}, then doc_save and wait for the owner\'s yes.',
      needs: folder, confirm: true,
    ),
    HaleySkill(
      id: 'sheet.new', area: 'Documents', title: 'Create a blank spreadsheet',
      say: ['make a new spreadsheet called groceries', 'create a blank workbook'],
      cues: ['new spreadsheet', 'blank spreadsheet', 'create spreadsheet', 'new workbook', 'blank workbook', 'create workbook', 'new document', 'blank document', 'create document'],
      route: SkillRoute.tool, actions: ['sheet_create', 'doc_open'],
      recipe: 'sheet_create {"name": <name the owner said>, "in": <folder if said>}; it reads back and waits for yes. Never overwrites.',
      needs: folder, confirm: true,
    ),
    HaleySkill(
      id: 'doc.write', area: 'Documents', title: 'Write a new document',
      say: ['write a short document about caring for a houseplant', 'draft a letter to my landlord about the heater'],
      cues: ['write document', 'create document about', 'write letter', 'draft letter', 'cover letter',
        'write report', 'draft report', 'write essay', 'write story', 'write memo', 'draft memo', 'packing list',
        'make list', 'write page', 'type page'],
      route: SkillRoute.tool, actions: ['doc_write', 'doc_edit_text'],
      recipe: 'doc_write {"about": <what they asked for>, "title": <2-6 words>, "format": docx unless txt or pdf said}; it reads back the file and folder and waits for yes. Never overwrites.',
      needs: folder, confirm: true,
    ),
    HaleySkill(
      id: 'file.new_text', area: 'Files', title: 'Make a new text file',
      say: ['create a file called groceries that says milk and eggs', 'make a text file called packing'],
      cues: ['create file', 'make file', 'text file', 'new file', 'write file'],
      route: SkillRoute.direct,
      via: 'FileRequest newtext, HaleyFolderOps.prepareNewText: read back, made after a yes in the approved folder; an existing name is refused',
      needs: folder, confirm: true,
    ),
    HaleySkill(
      id: 'doc.edit_text', area: 'Documents', title: 'Change text in a document',
      say: ['replace Monday with Tuesday in this document', 'fix the title in my letter'],
      cues: ['add a paragraph about', 'fix the spelling in', 'replace with document', 'change text', 'replace text', 'edit text', 'fix text', 'edit document', 'change document', 'edit letter', 'in my letter', 'fix title'],
      route: SkillRoute.tool, actions: ['doc_open', 'doc_edit_text', 'doc_save'],
      recipe: 'doc_open if needed, doc_edit_text {"from": <exact text>, "to": <new text>}, then doc_save and wait for yes.',
      needs: folder, confirm: true,
    ),
    HaleySkill(
      id: 'slides.edit', area: 'Documents', title: 'Edit a presentation',
      say: ['add a slide titled Summary', 'change the title on slide 2 to Results', 'change slide 3 title to Costs', 'add a slide about sales'],
      cues: ['add a bullet to slide', 'make slide text bigger', 'add slide', 'add a slide', 'title on slide', 'edit slide', 'change slide', 'edit presentation', 'new slide'],
      route: SkillRoute.direct, via: 'HaleySlides saves a separate PPTX in Files',
      needs: folder, confirm: true, status: SkillStatus.partial,
      gap: 'Title changes and appended title slides save a copy. Other edits use Office.',
    ),
    HaleySkill(
      id: 'doc.save_copy', area: 'Documents', title: 'Save a copy',
      say: ['save a copy', 'save this as a pdf', 'save it'],
      cues: ['save copy', 'save as', 'save document', 'save workbook', 'save spreadsheet', 'save file', 'save it', 'save this'],
      route: SkillRoute.tool, actions: ['doc_save'],
      recipe: 'doc_save {"format": <one of SAVE AS>}; it reads back and waits. On a name clash ask for a new name; never overwrite.',
      needs: folder, confirm: true,
    ),
    HaleySkill(
      id: 'doc.translate_pdf', area: 'Documents', title: 'Translate a document to PDF',
      say: ['translate this document to French', 'translate this page to Spanish and save a pdf'],
      cues: ['translate document', 'translate file', 'translate pdf', 'translate page', 'translate this into', 'translate this to'],
      route: SkillRoute.tool, actions: ['doc_open', 'doc_read', 'doc_translate', 'doc_save'],
      recipe: 'doc_open if needed, then doc_translate {"to": <language>, "pdf": true}: it reads, translates and reads back a new PDF copy; wait for yes.',
      needs: folder, confirm: true, status: SkillStatus.partial,
      gap: 'Works; translation fidelity (descriptors, names, numbers) still to verify.',
    ),
    HaleySkill(
      id: 'doc.chart_from_photo', area: 'Documents', title: 'Chart from a photo or table',
      say: ['make a chart from this receipt', 'look at this photo and graph it'],
      cues: ['chart photo', 'chart receipt', 'chart table', 'chart from', 'graph photo', 'graph table', 'graph from', 'make chart', 'make graph', 'chart this', 'graph this', 'photo graph it', 'photo chart it'],
      route: SkillRoute.tool, actions: ['doc_open', 'doc_read', 'doc_edit_cell'],
      recipe: 'doc_open the photo if needed, doc_read (makes the table and a chart draft), fix cells with doc_edit_cell only if the owner says so, then done. A CHART question is for the owner.',
      needs: folder,
    ),
    HaleySkill(
      id: 'doc.email_draft', area: 'Documents', title: 'Prepare an email draft for review',
      say: ['email this chart to sam@example.com', 'draft an email with this document'],
      cues: ['email document', 'email chart', 'email this', 'email file', 'draft email', 'prepare email', 'send document', 'send chart'],
      route: SkillRoute.tool, actions: ['doc_draft'],
      recipe: 'doc_draft {"to": <the one address the owner said>}; it opens Android\'s review. Never send, never guess an address.',
      confirm: true,
    ),
    HaleySkill(
      id: 'doc.capture', area: 'Documents', title: 'Take a photo of a document',
      say: ['scan this page', 'take a picture of this receipt'],
      cues: ['scan page', 'scan receipt', 'scan document', 'scan this', 'photo receipt', 'capture document', 'picture receipt', 'photograph'],
      route: SkillRoute.tool, actions: ['doc_capture'],
      recipe: 'doc_capture (Android camera, then it reads the photo), then done and say what was found.',
      via: 'HaleyDocumentVoice camera capture, then doc.read',
      needs: 'Camera', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'doc.photo_chart_draft', area: 'Documents', title: 'Photo to chart to email draft',
      say: ['take a photo of this table, chart it and email it to sam@example.com', 'scan this receipt and graph it'],
      cues: ['scan receipt graph', 'scan receipt chart', 'scan table chart', 'scan table graph', 'photo table chart', 'photo chart email', 'photo graph email', 'scan chart', 'scan graph', 'photo and chart', 'chart it and email', 'graph it and email'],
      route: SkillRoute.tool, actions: ['doc_capture', 'doc_edit_cell'],
      recipe: 'doc_capture reads the page into a chart for owner review. Stop for a CHART question or permission refusal. Do not use the original-photo draft for a chart.',
      needs: 'Camera', confirm: true,
    ),
    HaleySkill(
      id: 'doc.folder_ops', area: 'Documents', title: 'Rename, copy or move a file',
      say: ['rename the budget file to budget 2026', 'move this file to archive'],
      cues: ['rename file', 'rename document', 'copy file', 'move file', 'move document', 'rename workbook', 'copy document', 'move to folder', 'copy to folder'],
      route: SkillRoute.tool, actions: ['folder_list', 'file_rename', 'file_copy', 'file_move'],
      recipe: 'file_rename {"file","to"}, file_copy or file_move {"file","to_folder"}; each reads back and waits for yes. If a name is unclear, folder_list and ask.',
      needs: folder, confirm: true,
    ),
    HaleySkill(
      id: 'doc.batch_files', area: 'Documents', title: 'Rename, sort or tidy many files at once',
      say: ['rename all the photos in holiday to beach day', 'sort my haley folder by type', 'find duplicate files in downloads', 'move all the pdfs to taxes'],
      cues: ['rename all', 'number all', 'rename every', 'sort folder', 'sort files', 'sort my', 'by type', 'organize folder', 'organise folder', 'tidy folder', 'duplicate files', 'find duplicates', 'move all', 'copy all', 'delete all', 'all the pdfs', 'all the photos'],
      route: SkillRoute.tool, actions: ['folder_list', 'file_batch'],
      recipe: 'file_batch {"op","folder","match"} plus name/replace/with/case/prefix/suffix to rename, or to_folder to move or copy. One read-back with a count, then yes. Duplicates move aside.',
      needs: folder, confirm: true,
    ),

    // ---- Pictures and sound ---------------------------------------------------------------
    HaleySkill(
      id: 'media.picture', area: 'Media', title: 'Make a picture',
      say: ['make a picture of a green rabbit', 'draw three pictures of a castle',
          'make a wide picture of a lighthouse with 8 steps', 'a picture of a fox with the same seed', 'make it wider', 'change the style', 'another one like that'],
      cues: ['make picture', 'make image', 'draw', 'generate picture', 'generate image', 'create picture', 'create image', 'paint', 'picture of', 'image of', 'pictures of', 'make it wider', 'change the style', 'another one like that'],
      route: SkillRoute.tool, actions: ['media_image_generate'],
      recipe: 'media_image_generate {"description": <what to draw, in the owner\'s words>} once per picture asked for (default one), then done. '
          'Size, steps and seed the owner said may go as width, height, steps, seed params.',
      via: 'Picture settings (shape or size, steps, seed, "same seed") are read from the words by HaleyPictureOptions on every Dart path '
          'and set by hand on the Generated images screen; FLUX uses them, the small model makes one square size. '
          'After the wake phrase over another app, one picture is made and shown in the wake panel without opening Haley (HaleyAssistantSessionService.makePicture); "show me the last picture we made" shows the newest library picture in the same panel (showLastPicture), and "show my last four pictures" shows up to six numbered thumbnails there (showLastPictures)',
    ),
    HaleySkill(
      id: 'media.picture_adjust', area: 'Media', title: 'Adjust a picture (rotate, crop, brightness)',
      say: ['rotate the picture to the left', 'crop it to a square', 'make the picture brighter and more colourful', 'make it black and white', 'clean up this photo for reading', 'redo picture edit', 'save the edited picture as Garden', 'show the original side by side'],
      cues: ['rotate the picture', 'picture to the left', 'picture to the right', 'crop it', 'crop picture', 'crop square', 'crop to', 'flip it', 'mirror it', 'black and white', 'greyscale', 'grayscale', 'picture brighter', 'picture darker', 'more contrast', 'less contrast', 'more colourful', 'clean up photo', 'photo for reading', 'resize picture', 'undo edit', 'redo picture edit', 'save the edited picture as', 'show the original side by side'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'Direct answer on the picture in front (picture board card or image panel): Android Bitmap and ColorMatrix, no model (haley/picture_edit). Each edit is kept as a new copy in the private picture library; "undo" shows the earlier one.',
      gap: 'Changing what is in a picture ("make the cow purple") goes to media.picture_edit. Pictures in the Haley folder are not editable here yet.',
    ),
    HaleySkill(
      id: 'media.picture_board', area: 'Media', title: 'Show several pictures as movable cards',
      say: ['messy table', 'turn off messy table', 'stop docking the cards', 'show my last four pictures', 'put them side by side', 'stack them', 'close the second one', 'open the first one', 'enlarge the second one', 'open my picture table', 'move the card to the left', 'dock it to the left', 'minimize the second card', 'undock them', 'move the second card to the top of the dock'],
      cues: ['messy table', 'stop docking', 'card to the left', 'card to the right', 'what is picture number', 'describe picture number', 'describe the second one', 'last pictures', 'last four pictures', 'last three pictures', 'pictures as cards', 'picture table', 'work table', 'line them up', 'enlarge the', 'shrink the', 'side by side', 'stack them', 'spread them out', 'close the second', 'close that one', 'close the pictures', 'open the first one', 'open the second one', 'bring to the front', 'dock it', 'dock them', 'dock the card', 'dock the picture', 'undock', 'minimize the card', 'fold the card', 'top of the dock', 'bottom of the dock', 'up the dock', 'down the dock'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'Cards over the current screen (HaleyPictureBoardOverlay): drag, pinch to size, twist to turn, tap for full screen in the photo_view viewer, hold for save and share; voice arranges, sizes, closes and opens them. New pictures join the table while it is open. Cards dock: let one go against a screen edge and it docks there folded to its title, let one go on a dock and it joins it, drag a dock by its grip and it moves as one, drag a title along its dock to reorder it (the others slide apart to show where it lands) ("dock it on the left", "minimize the second one", "move the second card to the top of the dock", "undock them", "move the card to the left", "bring back the second one"). The same table and docks show over other apps from the wake panel (HaleyCardHost).',
    ),
    HaleySkill(
      id: 'media.all_cards', area: 'Media', title: 'Close, dock or organize all the cards',
      say: ['close all cards', 'dock all the cards', 'dock all the cards on the right', 'undock all the cards', 'organize the cards by type', 'organize the cards by time', 'put them in a grid', 'cascade the cards'],
      cues: ['close all cards', 'close all the cards', 'dock all cards', 'dock all the cards', 'undock all', 'organize cards', 'organise cards', 'organize the cards', 'organise the cards', 'arrange the cards', 'sort the cards', 'cards by type', 'cards by time', 'cards newest first', 'them in a grid', 'cards in a grid', 'cascade the cards', 'cascade them'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'The All cards section of every card\'s hold menu (pictures on the card layer and, over other apps, the wake panel\'s own cards): Close all, Dock all (left unless an edge is picked: left, top, right, bottom), Undock all while something is docked, and one Organize row whose flyout offers grid, side by side, stack, by type and by time (newest first). The same commands by voice on both engines (HaleyPictureBoard.allCards; the panel asks the card layer through haley/card_host "allCards").',
    ),
    HaleySkill(
      id: 'media.sound', area: 'Media', title: 'Make a sound',
      say: ['make the sound of rain', 'generate a five second sound of a door creak'],
      cues: ['make sound', 'generate sound', 'make audio', 'generate audio', 'sound of', 'create sound', 'sound effect'],
      route: SkillRoute.tool, actions: ['media_audio_generate'],
      recipe: 'media_audio_generate {"description": <sound>, "seconds": <2-11, default 4>}, then done.',
    ),
    HaleySkill(
      id: 'media.list', area: 'Media', title: 'Show what I made',
      say: ['show my pictures', 'what pictures have you made', 'open my media library'],
      cues: ['show pictures', 'my pictures', 'show images', 'media library', 'my sounds', 'show sounds', 'what made'],
      route: SkillRoute.tool, actions: ['media_list'],
      recipe: 'media_list, then done and say what is there.',
    ),
    HaleySkill(
      id: 'media.viewer', area: 'Media', title: 'Look at a picture (zoom, rotate, save, share)',
      offer: 'Show it', accepts: ['picture', 'pdf', 'table', 'text'],
      say: ['zoom in', 'next picture', 'rotate it', 'save this picture', 'make it a card', 'close the picture'],
      cues: ['zoom in', 'zoom out', 'next picture', 'previous picture', 'rotate picture', 'rotate it', 'save picture', 'share picture', 'close picture', 'make it a card', 'as a card', 'card view'],
      route: SkillRoute.direct, via: 'HaleyPictureViewer voice commands. Each picture switches between full screen and a card: the Card button (or "make it a card") in the viewer, the full-screen button or a tap on the card. Pictures picked from the recents row open as cards.',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'media.describe', area: 'Media', title: 'Describe a picture',
      offer: 'Tell me what is in it', accepts: ['picture'],
      say: ['what is in this picture', 'describe this photo'],
      cues: ['describe picture', 'describe photo', 'describe image', 'what in picture', 'what in photo',
        'what is in this picture', 'what is in this photo', "what's in this picture", "what's in this photo",
        "what's in this image", 'look at this', 'what do you see'],
      route: SkillRoute.direct, via: 'Use the current visible picture and the bundled local vision bridge.',
      needs: 'A chosen picture and the installed local vision model', status: SkillStatus.needsDeviceTest,
      gap: 'Offline description needs the Gemma vision file on the phone.',
    ),

    // ---- Memory ---------------------------------------------------------------------------
    HaleySkill(
      id: 'memory.save', area: 'Memory', title: 'Remember something',
      say: ['remember that my locker code is on the fridge', 'remember my wifes birthday is in May'],
      cues: ['remember that', 'remember my', 'make a note that', 'dont forget'],
      route: SkillRoute.direct, via: 'Owner memory gate (read-back, then yes); on the wake card too, only unlocked, the yes armed once the read-back was spoken in full',
      confirm: true, status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'memory.learned', area: 'Memory', title: 'What she has learned, and forgetting one of those',
      say: ['what have you learned', 'show me everything you have learned', 'forget what you learned about spotify'],
      cues: ['what have you learned', 'forget what you learned', 'you have learned', 'unlearn', 'taught you'],
      route: SkillRoute.direct,
      via: 'HaleyLearningIndex: names, meanings, switch routes, taught skills, workflows, macros and always-allow choices, each read and forgotten in its own store',
      confirm: false, status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'personality.evolve', area: 'Memory', title: 'Self-evolve: add what she learned to her personality notes',
      say: ['self evolve', 'grow your personality notes', 'what have you learned about me'],
      cues: ['self evolve', 'evolve yourself', 'personality notes', 'learned about me', 'what have you learned about me'],
      route: SkillRoute.direct,
      via: 'HaleyPersonalityGrowth: reads back the new lines (and any it folds away to stay short), saves them '
          'to the encrypted owner memory only after a yes; learning switches in Settings > Personality, off by default',
      confirm: true, status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'personality.undo', area: 'Memory', title: 'Undo the last self-evolve',
      say: ['undo last evolve', 'undo the last personality change'],
      cues: ['undo last evolve', 'undo evolve', 'undo personality'],
      route: SkillRoute.direct, via: 'HaleyPersonalityGrowth.undo (the last 10 versions are kept)',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'personality.versions', area: 'Memory', title: 'Personality version history',
      say: ['roll back two evolves', "undo yesterday's evolve", 'show the personality version history'],
      cues: ['personality versions', 'personality version history', "yesterday's evolve", 'evolves back'],
      route: SkillRoute.direct, via: 'HaleyPersonalityGrowth.handleVersionVoice and restore; Settings, Version history',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'look.match', area: 'App', title: "Match my phone's theme, or go back to Haley classic",
      say: ["match my phone's theme", 'go back to classic'],
      cues: ["phone's theme", 'classic theme', 'back to classic'],
      route: SkillRoute.direct, via: 'HaleyLook (Settings, Appearance, Look)',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'look.learn', area: 'App', title: 'Learn my colours from the home screen',
      say: ['learn my home screen', 'copy the colours of my home screen'],
      cues: ['home screen colours', 'learn my home screen'],
      route: SkillRoute.direct, via: 'HaleyLook.learnFromHomeScreen (after a yes; screen control)',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'speech.details', area: 'Voice', title: 'Hear the details again, or after a short spoken summary',
      say: ['give me the details', 'read the full thing', 'what was the file path', 'keep going'],
      cues: ['details', 'full thing', 'file path', 'keep going'],
      route: SkillRoute.direct, via: 'HaleyPhrasing.details (also on the headless engine)',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'speech.short', area: 'Voice', title: 'Short answers on or off (full answers are the default)',
      say: ['turn on short answers', 'give me short answers', 'give me full answers'],
      cues: ['short answers', 'full answers', 'brief answers', 'answer in full'],
      route: SkillRoute.direct, via: 'HaleyOwnSettings, HaleyPhrasing.shortAnswers; Settings, Short answers',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'speech.variety', area: 'Voice', title: 'Say repeated lines in varied ways',
      say: ['(automatic; Settings, Say things in varied ways)'],
      cues: ['varied ways', 'paraphrase', 'say it differently'],
      route: SkillRoute.direct, via: 'HaleyPhrasing.forSpeech, cache filled by EmbeddedHaleyChat rephrase',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'backup.make', area: 'Memory', title: 'Back up workflows, memory and settings',
      say: ['back up my haley', 'make a backup of my settings'],
      cues: ['back up', 'backup', 'make backup', 'export settings', 'save backup'],
      route: SkillRoute.direct, confirm: true,
      via: 'Jarvis settings, Backup and restore: one tap, owner passphrase (AES-256-GCM); secrets never included',
    ),
    HaleySkill(
      id: 'backup.move', area: 'Memory', title: 'Move Haley to another copy',
      say: ['bring my haley over', 'move haley to the new app'],
      cues: ['bring my haley over', 'move haley', 'transfer haley', 'move to the new haley', 'import my haley'],
      route: SkillRoute.direct, confirm: true,
      via: 'Jarvis settings, Bring my Haley over: one file locked with six words, checked to the last byte before anything is replaced; account sign-ins never go along',
    ),
    HaleySkill(
      id: 'backup.restore', area: 'Memory', title: 'Restore from a backup',
      say: ['restore my backup', 'restore haley from a backup file'],
      cues: ['restore backup', 'restore from backup', 'import backup', 'restore haley', 'restore settings'],
      route: SkillRoute.direct, confirm: true,
      via: 'Jarvis settings, Backup and restore: passphrase, shows what is inside, replaces only the ticked parts',
    ),
    HaleySkill(
      id: 'memory.day_history', area: 'Memory', title: 'Review the day’s conversation',
      say: ['what did we talk about yesterday', 'what did we discuss today'],
      cues: ['what did we talk about yesterday', 'what did we discuss today'],
      route: SkillRoute.direct,
      via: 'Reads grounded dated excerpts of the owner’s saved local history, not a model summary. Unlock before reviewing.',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'memory.recall', area: 'Memory', title: 'Recall something',
      say: ['what do you remember about my locker', 'do you remember my wifes birthday'],
      cues: ['what remember', 'do you remember', 'what know about', 'recall'],
      route: SkillRoute.direct, via: 'Owner memory gate (memory_search)',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'memory.forget', area: 'Memory', title: 'Correct or forget something',
      say: ['forget my locker code', 'that is wrong, my birthday is in June'],
      cues: ['forget my', 'forget that', 'forget about', 'that wrong', 'correct that'],
      route: SkillRoute.direct, via: 'Owner memory gate (read-back, then yes). The forget itself is kept as a keyed fingerprint with no readable words (HaleyForgotten), so her other device drops its own copy when the two are paired.',
      confirm: true, status: SkillStatus.ready,
    ),

    HaleySkill(
      id: 'memory.starter_files', area: 'Memory', title: 'Starter files (SOUL, USER, AGENT)',
      say: ['show my starter files', 'export my soul file', 'edit the agent file'],
      cues: ['starter files', 'soul file', 'user file', 'agent file', 'soul md', 'agent md', 'user md', 'export soul'],
      route: SkillRoute.direct, via: 'Haley settings: show starter files opens the existing Hermes SOUL.md, USER.md, AGENT.md section. Editing and Export as files stay on that screen.',
      status: SkillStatus.partial,
      gap: 'Wake opens the foreground view only when unlocked. There is no import from a file yet (paste into the editor instead).',
    ),

    // ---- Workflows ------------------------------------------------------------------------
    HaleySkill(
      id: 'workflow.run', area: 'Workflows', title: 'Run a saved workflow',
      say: ['run my morning workflow', 'start the report pipeline'],
      cues: ['run workflow', 'start workflow', 'run pipeline', 'start pipeline', 'run routine', 'run my'],
      route: SkillRoute.direct, via: 'HaleyIntercepts workflow_run / Pipeline Studio voice',
      confirm: true,
    ),
    HaleySkill(
      id: 'workflow.list', area: 'Workflows', title: 'List my workflows',
      say: ['what workflows do I have', 'list my pipelines'],
      cues: ['list workflows', 'what workflows', 'my workflows', 'list pipelines', 'my pipelines'],
      route: SkillRoute.direct, via: 'HaleyIntercepts workflow_list / Pipeline Studio voice',
    ),
    HaleySkill(
      id: 'studio.open', area: 'Workflows', title: 'Open Pipeline Studio',
      say: ['open the pipeline studio', 'show me the studio'],
      cues: ['open studio', 'pipeline studio', 'show studio'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice / home button (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'workflow.build', area: 'Workflows', title: 'Build or edit a workflow by voice',
      say: ['connect step 1 to step 3', 'set the instruction of step 3 to make it short', 'remove step 4'],
      cues: ['connect step', 'disconnect step', 'remove step', 'delete step', 'set step', 'duplicate step', 'copy step', 'new workflow', 'list steps'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.run', area: 'Workflows', title: 'Run, step through, pause or stop the open workflow',
      say: ['run the workflow with a red fox', 'step through the workflow', 'pause the workflow', 'stop the workflow'],
      cues: ['run the workflow', 'step through workflow', 'pause workflow', 'stop workflow', 'cancel workflow', 'continue workflow', 'next step'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: run, step, pause, continue, stop. From Home, run a saved text-only workflow by exact name; add with input and your text if needed.',
    ),
    HaleySkill(
      id: 'studio.queue', area: 'Workflows', title: 'Queue workflow runs',
      say: ['queue the workflow with a blue whale', 'clear the queue', 'what is in the queue'],
      cues: ['queue workflow', 'queue the workflow', 'clear queue', 'in the queue', 'cancel all runs'],
      route: SkillRoute.direct, via: 'Pipeline Studio queue (StudioSession.enqueue)',
    ),
    HaleySkill(
      id: 'studio.results', area: 'Workflows', title: 'Show results and run history',
      say: ['show the last result', 'read the run history'],
      cues: ['last result', 'show results', 'run history', 'read history', 'workflow results'],
      route: SkillRoute.direct, via: 'Pipeline Studio results and History (picture viewer for pictures)',
    ),
    HaleySkill(
      id: 'studio.templates', area: 'Workflows', title: 'Start from a workflow template',
      say: ['list the templates', 'load the sound effect template'],
      cues: ['templates', 'template', 'load template', 'use template', 'list templates'],
      route: SkillRoute.direct, via: 'Pipeline Studio templates (studio_templates.dart)',
    ),
    HaleySkill(
      id: 'studio.manage', area: 'Workflows', title: 'Save, rename, duplicate, delete, import or export a workflow',
      say: ['save the workflow as posters', 'rename the workflow posters to big posters', 'import a workflow from the clipboard', 'duplicate the workflow'],
      cues: ['save workflow', 'save the workflow', 'rename workflow', 'rename the workflow', 'duplicate workflow', 'delete workflow', 'export workflow', 'import workflow', 'copy workflow'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice and Workflows sheet',
      confirm: true,
    ),
    HaleySkill(
      id: 'studio.bypass', area: 'Workflows', title: 'Bypass, collapse or expand a step',
      say: ['bypass step 2', 'collapse step 1', 'expand step 1'],
      cues: ['bypass step', 'skip step', 'collapse step', 'expand step', 'fold step', 'unfold step'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice / step sheet',
    ),
    HaleySkill(
      id: 'studio.reuse', area: 'Workflows', title: 'Redo every step on the next run',
      say: ['redo every step', 'forget the reused results'],
      cues: ['redo every step', 'redo everything', 'reused results', 'cached results'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice / Studio settings',
    ),
    HaleySkill(
      id: 'workflow.teach', area: 'Workflows', title: 'Learn a routine from me',
      say: ['learn this routine', 'when I say good night, do these steps', 'record macro rock station', 'teach Haley my rock station', 'save macro', 'run macro rock station'],
      cues: ['learn routine', 'teach routine', 'record macro', 'teach haley', 'save macro', 'run macro', 'replay macro', 'when i say', 'save this as routine', 'learn this'],
      route: SkillRoute.direct,
      via: 'Routine memory, as taught skills (HaleyTaughtSkills, HaleySkillLift, HaleySkillRunner). "record macro <name>" watches one demonstration through screen control and keeps what it achieved: which app, what started playing, which setting changed, with typed text as a blank you can change when asking. Asking by the name (or a saying added on the Skills card) runs it by the most direct way first: an Android action, then the shell route if you switched it on, then the recorded screen steps, each checked against the real result. A named skill never falls back to free planning. Password and payment fields are never recorded. Plain "start recording" is the audio studio.',
      needs: screenControl, confirm: true, status: SkillStatus.needsDeviceTest,
      gap: 'Not yet run on the phone. Screen steps run from the wake card too, on the app under it, while the phone is unlocked. Settings a skill can set are brightness and volume (Wi-Fi and Bluetooth only by the shell route). The shell route needs Shizuku started and allowed by you.',
    ),
    HaleySkill(
      id: 'phone.shortcut', area: 'Device', title: 'Start a home-screen shortcut by name',
      say: ['start the gym shortcut', 'open my morning shortcut', 'open the vlc shortcut called hemlock groves'],
      cues: ['shortcut', 'home screen shortcut', 'desktop shortcut', 'start shortcut', 'open shortcut'],
      route: SkillRoute.direct,
      via: 'HaleyShell.shortcuts / startShortcut through HaleySkillPhone.shortcutAnswer. Reads the shortcuts pinned to the home screen from the phone itself and starts the one named, for any app. Not word for word, the name is matched by sound and spelling (HaleyNameMatch): one clear winner starts, two or three close ones are offered ("Did you mean HYMLOCK Groves or Groceries?") and the pick is remembered for those words. Without the word "shortcut" an app of that name always wins and only a very close shortcut is offered. Never a guess between two.',
      status: SkillStatus.needsDeviceTest,
      gap: 'Needs the shell route switched on on the Skills card and a shell ready. A shortcut that carries hidden extra values cannot be started this way.',
    ),
    HaleySkill(
      id: 'phone.name_choice', area: 'Device', title: 'Answer "Did you mean …?" about a name',
      say: ['neither of them', 'i meant the first shortcut'],
      cues: ['did you mean', 'neither of them', 'i meant the'],
      route: SkillRoute.direct,
      via: 'HaleyNameMatch.reply through HaleySkillPhone.answer. When a shortcut name was close but not sure, Haley asks which one; "the first one", "yes", the name itself, or "neither" answers within 90 seconds. The pick runs and is remembered for what was heard. Misheard contact names are found the same way when texting, and "open <app>" in Haley screen offers the installed apps that sound close.',
      status: SkillStatus.needsDeviceTest,
      gap: 'Asks and remembers for shortcuts and apps in Haley screen. For contacts, files and apps on the wake panel the close names are only said back (never acted on); say it again with the name. Taught skills still match as before.',
    ),
    HaleySkill(
      id: 'phone.shell', area: 'Device', title: 'Pair and restart my own shell',
      say: ['pairing code 123456'],
      cues: ['pairing code', 'pair shell', 'skill shell', 'restart the shell', 'wireless debugging'],
      route: SkillRoute.direct,
      via: 'HaleyAdbShell (channel haley/adb) and HaleyShell. A shell client inside Haley, paired once through Wireless debugging with the six-digit code typed into her notification or said to her; no PC and no other app. Shizuku is used instead when it is running. After a phone restart she shows "My skill shell is off" with a Restart button only when something you asked for needs it.',
      confirm: true, status: SkillStatus.needsDeviceTest,
      gap: 'Android only allows Wireless debugging on Wi-Fi. After a phone restart she opens Developer options for your tap; she never switches Wireless debugging on herself. Off until you turn the shell route on.',
    ),
    HaleySkill(
      id: 'queue.row', area: 'Workflows', title: 'Cancel or stop one thing in the queue',
      say: ['cancel step 2', 'stop step 1'],
      cues: ['cancel step', 'stop step', 'skip step', 'cancel everything left'],
      route: SkillRoute.direct,
      via: 'HaleyRun.stopStep from the queue card rows (Home and the wake panel) and by voice. A waiting row is taken out of line, a running one is asked to stop and says so honestly when it cannot; each row shows its place in line or its real progress.',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'queue.dismiss', area: 'Workflows', title: 'Put the finished queue away',
      say: ['dismiss the queue', 'close the queue box'],
      cues: ['dismiss queue', 'close queue', 'hide queue', 'clear queue', 'swipe queue away'],
      route: SkillRoute.direct,
      via: 'HaleyRuns.dismiss: swipe the finished queue card left, tap its X, or say it. The run stays in Things Done. A queue still going is cancelled first, not hidden.',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'code.scratchpad', area: 'Workflows', title: 'Open the coding scratchpad',
      say: ['open the scratchpad', 'show the JavaScript scratchpad', 'open the code scratchpad'],
      cues: ['scratchpad', 'open scratchpad', 'show javascript scratchpad'],
      route: SkillRoute.direct, via: 'Haley voice and typed scratchpad open route (Run stays on-screen)',
    ),

    // ---- Pipeline Studio steps (one per node type; voice: "add a <step> step") -------------
    HaleySkill(
      id: 'studio.node.trigger.manual', area: 'Pipeline Studio steps', title: 'Studio step: Start',
      say: ['add a start step'], cues: ['add start step', 'add start node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add start (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.voice', area: 'Pipeline Studio steps', title: 'Studio step: Voice phrase',
      say: ['add a voice phrase step'], cues: ['add voice phrase step', 'add voice phrase node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add voice phrase (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.schedule', area: 'Pipeline Studio steps', title: 'Studio step: At a time',
      say: ['add a at a time step'], cues: ['add at a time step', 'add at a time node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add at a time (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.unlock', area: 'Pipeline Studio steps', title: 'Studio step: When unlocked',
      say: ['add a when unlocked step'], cues: ['add when unlocked step', 'add when unlocked node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when unlocked (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.notification', area: 'Pipeline Studio steps', title: 'Studio step: When notified',
      say: ['add a when notified step'], cues: ['add when notified step', 'add when notified node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when notified (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.nfc', area: 'Pipeline Studio steps', title: 'Studio step: When NFC tag',
      say: ['add a when nfc tag step'], cues: ['add when nfc tag step', 'add when nfc tag node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when nfc tag (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.wake', area: 'Pipeline Studio steps', title: 'Studio step: When woken',
      say: ['add a when woken step'], cues: ['add when woken step', 'add when woken node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when woken (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.charging', area: 'Pipeline Studio steps', title: 'Studio step: When charging',
      say: ['add a when charging step'], cues: ['add when charging step', 'add when charging node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when charging (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.pocket', area: 'Pipeline Studio steps', title: 'Studio step: When in a pocket',
      say: ['add a when in a pocket step'], cues: ['add when in a pocket step', 'add when in a pocket node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when in a pocket (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.dark', area: 'Pipeline Studio steps', title: 'Studio step: When dark',
      say: ['add a when dark step'], cues: ['add when dark step', 'add when dark node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when dark (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.sensor', area: 'Pipeline Studio steps', title: 'Studio step: When a sensor reads',
      say: ['add a when a sensor reads step'], cues: ['add when a sensor reads step', 'add when a sensor reads node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when a sensor reads (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.walking', area: 'Pipeline Studio steps', title: 'Studio step: When walking',
      say: ['add a when walking step'], cues: ['add when walking step', 'add when walking node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when walking (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.place', area: 'Pipeline Studio steps', title: 'Studio step: When at a place',
      say: ['add a when at a place step'], cues: ['add when at a place step', 'add when at a place node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when at a place (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.trigger.bluetooth', area: 'Pipeline Studio steps', title: 'Studio step: When Bluetooth connects',
      say: ['add a when bluetooth connects step'], cues: ['add when bluetooth connects step', 'add when bluetooth connects node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add when bluetooth connects (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.triggers', area: 'Workflows', title: 'Start a workflow automatically',
      say: ['run my morning workflow at 8 every day', 'run my lights workflow when I get home', 'start my drive workflow when my car connects', 'stop running my lights workflow automatically'],
      cues: ['workflow automatically', 'run workflow at', 'workflow every day', 'workflow when unlock', 'workflow when notification', 'workflow nfc', 'automatic start', 'run workflow when i get', 'run workflow when', 'start workflow when my', 'workflow when connects', 'stop running workflow automatically'],
      route: SkillRoute.direct, confirm: true,
      via: 'StudioTriggers.attach (studio_triggers.dart): adds the trigger step to the saved workflow and turns on its switch; also by hand with the trigger steps in Pipeline Studio. Each kind is off until turned on',
    ),
    HaleySkill(
      id: 'studio.node.in.text', area: 'Pipeline Studio steps', title: 'Studio step: Text',
      say: ['add a text step'], cues: ['add text step', 'add text node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add text (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.number', area: 'Pipeline Studio steps', title: 'Studio step: Number',
      say: ['add a number step'], cues: ['add number step', 'add number node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add number (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.list', area: 'Pipeline Studio steps', title: 'Studio step: List',
      say: ['add a list step'], cues: ['add list step', 'add list node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add list (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.clipboard', area: 'Pipeline Studio steps', title: 'Studio step: Clipboard',
      say: ['add a clipboard step'], cues: ['add clipboard step', 'add clipboard node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add clipboard (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.document', area: 'Pipeline Studio steps', title: 'Studio step: Document',
      say: ['add a document step'], cues: ['add document step', 'add document node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add document (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.pictures', area: 'Pipeline Studio steps', title: 'Studio step: Recent pictures',
      say: ['add a recent pictures step'], cues: ['add recent pictures step', 'add recent pictures node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add recent pictures (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.camera', area: 'Pipeline Studio steps', title: 'Studio step: Camera photo',
      say: ['add a camera photo step'], cues: ['add camera photo step', 'add camera photo node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add camera photo (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.gallery', area: 'Pipeline Studio steps', title: 'Studio step: Pick pictures',
      say: ['add a pick pictures step'], cues: ['add pick pictures step', 'add pick pictures node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add pick pictures (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.mic', area: 'Pipeline Studio steps', title: 'Studio step: Listen',
      say: ['add a listen step'], cues: ['add listen step', 'add listen node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add listen (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.file', area: 'Pipeline Studio steps', title: 'Studio step: Pick a file',
      say: ['add a pick a file step'], cues: ['add pick a file step', 'add pick a file node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add pick a file (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.in.scan', area: 'Pipeline Studio steps', title: 'Studio step: Scan a page',
      say: ['add a scan a page step'], cues: ['add scan a page step', 'add scan a page node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add scan a page (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.join', area: 'Pipeline Studio steps', title: 'Studio step: Join',
      say: ['add a join step'], cues: ['add join step', 'add join node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add join (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.split', area: 'Pipeline Studio steps', title: 'Studio step: Split',
      say: ['add a split step'], cues: ['add split step', 'add split node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add split (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.template', area: 'Pipeline Studio steps', title: 'Studio step: Template',
      say: ['add a template step'], cues: ['add template step', 'add template node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add template (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.replace', area: 'Pipeline Studio steps', title: 'Studio step: Replace',
      say: ['add a replace step'], cues: ['add replace step', 'add replace node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add replace (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.regex', area: 'Pipeline Studio steps', title: 'Studio step: Pattern',
      say: ['add a pattern step'], cues: ['add pattern step', 'add pattern node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add pattern (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.wait', area: 'Pipeline Studio steps', title: 'Studio step: Wait',
      say: ['add a wait step'], cues: ['add wait step', 'add wait node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add wait (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.if', area: 'Pipeline Studio steps', title: 'Studio step: If contains',
      say: ['add a if contains step'], cues: ['add if contains step', 'add if contains node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add if contains (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.logic.compare', area: 'Pipeline Studio steps', title: 'Studio step: Compare',
      say: ['add a compare step'], cues: ['add compare step', 'add compare node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add compare (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.logic.switch', area: 'Pipeline Studio steps', title: 'Studio step: Switch',
      say: ['add a switch step'], cues: ['add switch step', 'add switch node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add switch (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.logic.math', area: 'Pipeline Studio steps', title: 'Studio step: Math',
      say: ['add a math step'], cues: ['add math step', 'add math node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add math (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.logic.repeat', area: 'Pipeline Studio steps', title: 'Studio step: Repeat',
      say: ['add a repeat step'], cues: ['add repeat step', 'add repeat node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add repeat (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.logic.pick', area: 'Pipeline Studio steps', title: 'Studio step: Pick item',
      say: ['add a pick item step'], cues: ['add pick item step', 'add pick item node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add pick item (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.ai.chat', area: 'Pipeline Studio steps', title: 'Studio step: Ask Haley',
      say: ['add a ask haley step'], cues: ['add ask haley step', 'add ask haley node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add ask haley (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.ai.translate', area: 'Pipeline Studio steps', title: 'Studio step: Translate',
      say: ['add a translate step'], cues: ['add translate step', 'add translate node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add translate (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.ai.describe', area: 'Pipeline Studio steps', title: 'Studio step: Describe picture',
      say: ['add a describe picture step'], cues: ['add describe picture step', 'add describe picture node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add describe picture (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.ai.ocr', area: 'Pipeline Studio steps', title: 'Studio step: Read text in picture',
      say: ['add a read text in picture step'], cues: ['add read text in picture step', 'add read text in picture node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add read text in picture (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.ai.image', area: 'Pipeline Studio steps', title: 'Studio step: Make picture',
      say: ['add a make picture step'], cues: ['add make picture step', 'add make picture node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add make picture (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.ai.audio', area: 'Pipeline Studio steps', title: 'Studio step: Make sound',
      say: ['add a make sound step'], cues: ['add make sound step', 'add make sound node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add make sound (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.pic.caption', area: 'Pipeline Studio steps', title: 'Studio step: Caption',
      say: ['add a caption step'], cues: ['add caption step', 'add caption node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add caption (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.out.play', area: 'Pipeline Studio steps', title: 'Studio step: Play sound',
      say: ['add a play sound step'], cues: ['add play sound step', 'add play sound node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add play sound (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.out.speak', area: 'Pipeline Studio steps', title: 'Studio step: Speak',
      say: ['add a speak step'], cues: ['add speak step', 'add speak node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add speak (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.tool.notes', area: 'Pipeline Studio steps', title: 'Studio step: Search notes',
      say: ['add a search notes step'], cues: ['add search notes step', 'add search notes node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add search notes (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.util.reroute', area: 'Pipeline Studio steps', title: 'Studio step: Reroute',
      say: ['add a reroute step'], cues: ['add reroute step', 'add reroute node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add reroute (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.tool.script', area: 'Pipeline Studio steps', title: 'Studio step: Script',
      say: ['add a script step'], cues: ['add script step', 'add script node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add script (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.tool.jarvis', area: 'Pipeline Studio steps', title: 'Studio step: Ask Haley to do',
      say: ['add a ask jarvis to do step'], cues: ['add ask jarvis to do step', 'add ask jarvis to do node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add ask jarvis to do (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.tool.battery_saver_on', area: 'Pipeline Studio steps', title: 'Studio step: Turn on battery saver',
      say: ['add a turn on battery saver step'], cues: ['add turn on battery saver step', 'add turn on battery saver node'],
      route: SkillRoute.direct, via: 'Runs only in an explicitly approved, unchanged workflow with a verified Android direct setting.',
    ),
    HaleySkill(
      id: 'studio.node.tool.wifi_on', area: 'Pipeline Studio steps', title: 'Studio step: Turn on Wi-Fi',
      say: ['add a turn on wi-fi step'], cues: ['add turn on wi-fi step', 'add turn on wi-fi node'],
      route: SkillRoute.direct, via: 'Runs only in an explicitly approved, unchanged workflow with a verified Android direct setting.',
    ),
    HaleySkill(
      id: 'studio.node.tool.wifi_off', area: 'Pipeline Studio steps', title: 'Studio step: Turn off Wi-Fi',
      say: ['add a turn off wi-fi step'], cues: ['add turn off wi-fi step', 'add turn off wi-fi node'],
      route: SkillRoute.direct, via: 'Runs only in an explicitly approved, unchanged workflow with a verified Android direct setting.',
    ),
    HaleySkill(
      id: 'studio.node.ai.plan', area: 'Pipeline Studio steps', title: 'Studio step: Plan steps',
      say: ['add a plan steps step'], cues: ['add plan steps step', 'add plan steps node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add plan steps (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.tool.memory', area: 'Pipeline Studio steps', title: 'Studio step: Recall memory',
      say: ['add a recall memory step'], cues: ['add recall memory step', 'add recall memory node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add recall memory (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.tool.app', area: 'Pipeline Studio steps', title: 'Studio step: Open app',
      say: ['add a open app step'], cues: ['add open app step', 'add open app node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add open app (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.out.show', area: 'Pipeline Studio steps', title: 'Studio step: Show result',
      say: ['add a show result step'], cues: ['add show result step', 'add show result node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add show result (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.out.view', area: 'Pipeline Studio steps', title: 'Studio step: Open pictures',
      say: ['add a open pictures step'], cues: ['add open pictures step', 'add open pictures node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add open pictures (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.out.save', area: 'Pipeline Studio steps', title: 'Studio step: Save pictures',
      say: ['add a save pictures step'], cues: ['add save pictures step', 'add save pictures node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add save pictures (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.out.file', area: 'Pipeline Studio steps', title: 'Studio step: Save to folder',
      say: ['add a save to folder step'], cues: ['add save to folder step', 'add save to folder node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add save to folder (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.out.copy', area: 'Pipeline Studio steps', title: 'Studio step: Copy',
      say: ['add a copy step'], cues: ['add copy step', 'add copy node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add copy (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.out.note', area: 'Pipeline Studio steps', title: 'Studio step: Save note',
      say: ['add a save note step'], cues: ['add save note step', 'add save note node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add save note (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.trim', area: 'Pipeline Studio steps', title: 'Studio step: Trim',
      say: ['add a trim step'], cues: ['add trim step', 'add trim node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add trim (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.lines', area: 'Pipeline Studio steps', title: 'Studio step: Normalize line endings',
      say: ['add a normalize line endings step'], cues: ['add normalize line endings step', 'add normalize line endings node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add normalize line endings (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.upper', area: 'Pipeline Studio steps', title: 'Studio step: Uppercase',
      say: ['add a uppercase step'], cues: ['add uppercase step', 'add uppercase node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add uppercase (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.lower', area: 'Pipeline Studio steps', title: 'Studio step: Lowercase',
      say: ['add a lowercase step'], cues: ['add lowercase step', 'add lowercase node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add lowercase (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.number', area: 'Pipeline Studio steps', title: 'Studio step: Number lines',
      say: ['add a number lines step'], cues: ['add number lines step', 'add number lines node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add number lines (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.text.count', area: 'Pipeline Studio steps', title: 'Studio step: Character count',
      say: ['add a character count step'], cues: ['add character count step', 'add character count node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add character count (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.pic.rotate', area: 'Pipeline Studio steps', title: 'Studio step: Rotate',
      say: ['add a rotate step'], cues: ['add rotate step', 'add rotate node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add rotate (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.pic.flip', area: 'Pipeline Studio steps', title: 'Studio step: Mirror',
      say: ['add a mirror step'], cues: ['add mirror step', 'add mirror node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add mirror (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.pic.resize', area: 'Pipeline Studio steps', title: 'Studio step: Resize',
      say: ['add a resize step'], cues: ['add resize step', 'add resize node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add resize (studio_voice.dart)',
    ),
    HaleySkill(
      id: 'studio.node.pic.filter', area: 'Pipeline Studio steps', title: 'Studio step: Filter',
      say: ['add a filter step'], cues: ['add filter step', 'add filter node'],
      route: SkillRoute.direct, via: 'Pipeline Studio voice: add filter (studio_voice.dart)',
    ),

    HaleySkill(
      id: 'studio.img2img', area: 'Pipeline Studio steps', title: 'Redraw a picture from a picture (image to image)',
      say: ['redraw this picture as a watercolor', 'turn this picture into a sketch'],
      cues: ['redraw picture', 'redraw this picture', 'turn picture into', 'turn this picture into', 'image to image'],
      route: SkillRoute.direct, via: 'Picture editor uses the front picture and the FLUX changer, keeping the original.',
      needs: 'A picture in front and the FLUX picture model',
    ),
    // ---- Voice and conversation -----------------------------------------------------------
    HaleySkill(
      id: 'talk.chat', area: 'Voice', title: 'Talk with Haley',
      say: ['tell me about black holes', 'explain how tides work'],
      cues: ['tell me about', 'explain'],
      route: SkillRoute.direct, via: 'Offline chat (Gemma) with Kokoro voice',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'talk.stop', area: 'Voice', title: 'Stop, cancel or go quiet',
      say: ['stop', 'cancel', 'never mind', "okay that's it", "I'm done for now", 'no thanks Haley', 'good night'],
      cues: ['stop', 'cancel', 'be quiet', 'stand down', 'never mind', "that's it", "i'm done", 'no thanks', 'good night', 'nothing else'],
      route: SkillRoute.direct, via: 'Wake stop words and barge-in',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'talk.multi', area: 'Voice', title: 'Several requests in one breath',
      say: ['do several things in one go', 'do these one after another'],
      cues: ['several things', 'one after another', 'in one go', 'in one breath', 'and then', 'after that'],
      route: SkillRoute.direct,
      via: 'HaleyMultiRequest splits the turn; JarvisService._runSteps (and HaleyHeadlessTurn.steps from the wake card) runs each '
          'step in order through its normal route as one HaleyRun. The queue card (HaleyRunCard; View queue button on the wake '
          'card) shows only when the run takes more than a few seconds: true states, Cancel on each waiting row, Approve/Deny '
          'or named choices on a step that needs you, the same by voice ("what is left", "cancel step two", "approve it"). '
          'Long jobs wait in line (none is dropped) and each card is in the recents list.',
      status: SkillStatus.needsDeviceTest,
      gap: 'From the wake card a step the headless tools do not own (a chat answer, the torch) fails with a reason instead of '
          'running. Voice-started long jobs inside Haley end as Outcome uncertain. No per-job progress bar on rows, no reorder, no retry button.',
    ),
    HaleySkill(
      id: 'talk.translate', area: 'Voice', title: 'Translate what I say',
      offer: 'Translate it', accepts: ['picture:words', 'pdf:words', 'table:words', 'text:words'],
      say: ['how do you say good morning in Spanish', 'translate thank you to French', 'start interpreter mode in English and Spanish'],
      cues: ['translate to', 'translate into', 'how say in', 'in spanish', 'in french', 'in german', 'start interpreter mode in English and Spanish'],
      route: SkillRoute.direct, via: 'HaleyTranslation for one phrase; Interpreter for hands-free two-way speech on Haley’s screen, with the hearing model. Say stop interpreting to end; listening also ends after half an hour. "Haley, wrong language" swaps the last turn; "open languages" or "get a Spanish voice" opens Languages in Model Vault.',
    ),
    HaleySkill(
      id: 'voice.wake_setup', area: 'Voice', title: 'Set up a different wake phrase',
      say: ['change the wake word', 'train a new wake phrase', 'change the wake phrase'],
      cues: ['change wake word', 'change wake phrase', 'train wake phrase', 'set new wake word'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'Opens the existing Wake phrase screen. The owner types, tests and saves the phrase there; no recording or change is made by this request.',
      gap: 'Verify wake handoff and a real test enrollment on the supported Android build.',
    ),
    HaleySkill(
      id: 'talk.voice', area: 'Voice', title: 'Change Haley\'s voice or wake phrase',
      say: ['change your voice', 'use a deeper voice', 'change your voice to George'],
      cues: ['change voice', 'deeper voice', 'your voice', 'wake phrase', 'wake word'],
      route: SkillRoute.direct, via: 'Voice picker and wake phrase settings',
      status: SkillStatus.partial, gap: 'Named installed voices work by voice. Wake phrase changes use settings.',
    ),

    // ---- Planning -------------------------------------------------------------------------
    HaleySkill(
      id: 'plan.todo', area: 'Planning', title: 'To-do list',
      say: ['add buy milk to my to-do list', 'what is on my list', 'remove buy milk from my to-do list'],
      cues: ['to-do', 'todo', 'to do list', 'my list', 'add task', 'my tasks'],
      route: SkillRoute.direct, via: 'Jarvis todo intent',
    ),
    HaleySkill(
      id: 'plan.notes', area: 'Planning', title: 'Notes',
      offer: 'Keep its words as a note', accepts: ['picture:words', 'pdf:words', 'table:words', 'text:words'],
      say: ['take a note', 'find my note about the garage', 'write this down: call the dentist', 'start a new note called trip ideas',
          'add eggs to my grocery note', 'what was my last note', 'read my notes from today', 'correct the note to say 3 PM instead of 2',
          "don't save that note", 'make a checklist with tape, scissors and labels', 'check off tape on that list'],
      cues: ['take note', 'new note', 'my notes', 'find note', 'note about', 'write this down', 'last note', 'grocery note', 'correct the note', 'save that note', 'checklist', 'check off'],
      route: SkillRoute.direct, via: 'Jarvis notes intent (also on the wake card)',
    ),
    HaleySkill(
      id: 'phone.modes', area: 'Device', title: 'Modes: study, night, focus, cinema',
      say: ['start cinema mode', 'turn on study mode', 'go into night mode'],
      cues: ['cinema mode', 'study mode', 'night mode', 'focus mode', 'work mode', 'movie mode', 'sleep mode'],
      route: SkillRoute.direct,
      via: 'HaleyCardModes on the screen and the wake card: sound, brightness and the lights at home, and only what changed is said; sentry stays with the screen',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'plan.place_reminder', area: 'Planning', title: 'Remind me when I arrive',
      say: ['remind me when I get home to take out the trash', 'list my location reminders', 'cancel my location reminder'],
      cues: ['remind me when i get', 'remind me when i arrive', 'location reminder', 'location reminders'],
      route: SkillRoute.direct,
      via: 'A private local Android notification on the next verified arrival at one saved place; no timed Clock fallback.',
      status: SkillStatus.needsDeviceTest,
      needs: 'Precise background location and notifications',
    ),
    HaleySkill(
      id: 'plan.reminder', area: 'Planning', title: 'Reminders (rung by the Clock app)',
      say: ['remind me to call Mom at 5 pm', 'remind me in 20 minutes to check the oven', 'set a reminder for 9 am tomorrow to pay rent'],
      cues: ['remind me', 'reminder', 'set a reminder'],
      route: SkillRoute.direct,
      via: 'HaleyStandardCommands._reminder: a labelled Clock timer ("in 20 minutes") or a labelled one-time Clock alarm ("at 5 pm", up to a day ahead), on the screen and on the wake card; a reminder further out or with no time is said plainly and nothing is set',
      status: SkillStatus.needsDeviceTest,
      gap: 'No dated reminders beyond the next day yet (the Clock app takes only the next occurrence of a time).',
    ),
    HaleySkill(
      id: 'plan.calendar', area: 'Planning', title: 'Calendar and reminders',
      offer: 'Put it on my calendar', accepts: ['picture:date', 'pdf:date', 'text:date'],
      say: ['what is on my calendar tomorrow', 'add an event tomorrow at 3 pm called dentist', 'put dentist on my calendar for friday at 10 am', 'move my dentist appointment', 'cancel the team meeting'],
      cues: ['calendar', 'schedule', 'appointment', 'add an event', 'new event', 'meeting'],
      route: SkillRoute.direct,
      via: 'HaleyRouter.calendar -> HaleyCalendar -> haley/calendar (Android calendar provider, every account the Calendar '
          'app shows): says what is on today, tomorrow, a named day or the week. Read on the phone; nothing is sent. New events, moves and removals are written there too, with no app opened, read back, and "undo" takes them back. A repeating event or one with guests opens in the Calendar app.',
      status: SkillStatus.needsDeviceTest,
      gap: 'Needs Android calendar permission: for changes she asks the first time, for reading on her own screen.',
    ),
    HaleySkill(
      id: 'plan.alarm', area: 'Planning', title: 'Set alarms and timers through Clock',
      say: ['set an alarm for 7 AM', 'turn on my 7 AM alarm', 'alarm for noon', 'set a timer for ten minutes', 'wake me up at quarter to seven on weekdays', 'set an alarm for eighteen hundred', 'set an alarm 30 minutes before 8', 'pull up my clock'],
      cues: ['my clock', 'the clock', 'clock app', 'set alarm', 'alarm for', 'set timer', 'timer for', 'wake me', 'wake me up', 'am alarm', 'alarm every', 'alarm for noon'],
      route: SkillRoute.direct, via: 'HaleyTimeWords reads the time (spoken or military, quarter and half, before or after a time, days, dates, repeats); HaleyStandardCommands hands it to the one Clock app (SET_ALARM, SET_TIMER) and checks the next alarm with Android; a single alarm further off than a day is rung by HaleyTimers',
      gap: 'Android has no request for an alarm on a date, so Haley rings those herself and they are not in the Clock app list. An alarm is called set only when Android shows it as the next one; otherwise she says she asked for it.',
    ),
    HaleySkill(
      id: 'plan.braindump', area: 'Planning', title: 'Split a brain dump into tasks',
      say: ['brain dump', 'I have a bunch of things to do'],
      cues: ['brain dump', 'bunch of things', 'multi task'],
      route: SkillRoute.direct, via: 'queue card (HaleyMultiRequest)',
    ),
    HaleySkill(
      id: 'plan.finance', area: 'Planning', title: 'Track spending',
      say: ['I spent 12 dollars on lunch', 'how much did I spend this week'],
      cues: ['i spent', 'spending', 'expenses', 'how much spend', 'budget'],
      route: SkillRoute.direct, via: 'Jarvis finance intent',
    ),

    // ---- Phone and device -----------------------------------------------------------------
    HaleySkill(
      id: 'phone.open_app', area: 'Device', title: 'Open an app',
      say: ['open the camera', 'launch YouTube', 'open Pandora', 'open the weather app', 'open V L C', 'install whatsapp', 'uninstall chrome', 'clear the cache for chrome', 'change my wallpaper'],
      cues: ['open app', 'launch', 'open camera', 'open phone settings', 'open youtube', 'open pandora', 'open maps', 'start app', 'open the weather app', 'open vlc', 'open v l c', 'install', 'uninstall', 'app info', 'clear the cache for', 'wallpaper'],
      route: SkillRoute.screen, actions: ['open_app'],
      via: 'After the wake phrase: the panel uses an exact installed app or a known alias. If more than one app fits, asks which. Opening a music app does not mean it played anything. Install opens the app store search; uninstall, app info and clear cache open Android App info for the one installed app of that name, where the owner taps; change my wallpaper opens the wallpaper picker.',
      recipe: 'open_app {"app": <app the owner said>}, then done.',
      needs: screenControl,
    ),
    HaleySkill(
      id: 'phone.do_on_screen', area: 'Device', title: 'Do something in another app',
      say: ['tap Send', 'search YouTube for guitar lessons', 'turn on dark mode in settings', 'open chrome and search for cats', 'open youtube and search for lofi music'],
      cues: ['search youtube', 'search for', 'and search for', 'tap', 'scroll', 'type in', 'click', 'in settings', 'on screen'],
      route: SkillRoute.screen,
      via: '"Open Chrome (or YouTube) and search for ..." and "search YouTube for ..." open that app at its results directly (HaleyStandardCommands, wake card too; online features on); anything else is done step by step on screen',
      actions: ['open_app', 'click_text', 'type_text', 'press_enter', 'scroll', 'press_back'],
      recipe: 'open_app, then click_text / type_text / press_enter / scroll from what is on SCREEN, one step at a time; done when the goal shows.',
      needs: screenControl,
    ),
    HaleySkill(
      id: 'sensor.spirit_level', area: 'Device', title: 'Live spirit level',
      say: ['turn on the level', 'open the bubble level'],
      cues: ['bubble level', 'spirit level tool'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'The Sensors screen displays a live local bubble while visible. The unlocked wake card brings the same screen forward.',
      gap: 'The live bubble, orientation and lifecycle remain to be verified on a physical Android phone.',
    ),
    HaleySkill(
      id: 'sensor.compass_display', area: 'Device', title: 'Live compass',
      say: ['open compass', 'show me the compass'],
      cues: ['open compass', 'show compass', 'show me the compass'],
      route: SkillRoute.direct,
      via: 'The on-device live Compass screen, foregrounded from the unlocked wake card.',
      status: SkillStatus.needsDeviceTest,
      gap: 'Verify physical calibration, rotation and lifecycle; missing or unreliable readings never stand in for a heading.',
    ),
    HaleySkill(
      id: 'phone.sensors', area: 'Device', title: 'Compass, spirit level, sound level, light, air pressure and altitude',
      say: ['which way is north', 'what direction am I facing', 'how bright is it in here',
        "what's the air pressure", "what's my altitude", 'how hot is my phone', 'is this straight', 'spirit level', 'how loud is it in here'],
      cues: ['which way is north', 'direction am i facing', 'compass heading', 'light level', 'how bright is it',
        'air pressure', 'barometer', 'altitude', 'elevation', 'how high am i', 'room temperature', 'how hot is my phone', 'is this straight', 'spirit level', 'is it level', 'how loud is it', 'noise level', 'sound meter'],
      route: SkillRoute.direct, via: 'HaleySensorFacts through HaleyDeviceFacts (one real reading, no permission; a phone without the sensor says so), in Haley and on the wake card',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'phone.sonar', area: 'Device', title: 'Measure the distance to a wall with sound',
      say: ['how far away is the wall', 'measure the distance to the wall', 'how far is the ceiling', 'use your sonar'],
      cues: ['how far away is the wall', 'how far is the wall', 'distance to the wall', 'how far is the ceiling', 'sonar', 'echolocation'],
      route: SkillRoute.direct, via: 'HaleySonar through HaleySensorFacts: two seconds of 17 to 21 kHz chirps from the speaker, the strongest echo timed on the microphone, nothing kept',
      needs: 'Microphone permission and the media volume up', status: SkillStatus.needsDeviceTest,
      gap: 'Only the distance, 1 to 16 feet, to a flat surface in front. Breathing, presence and finger gestures by sound are not built.',
    ),
    HaleySkill(
      id: 'phone.parking', area: 'Device', title: 'Remember where I parked and find the car again',
      say: ['I parked here', 'remember where I parked', 'where did I park', "where's my car", 'take me back to my car', 'I found my car'],
      cues: ['parked here', 'where i parked', 'where did i park', 'my car', 'back to my car', 'parking spot', 'found my car'],
      route: SkillRoute.direct,
      via: "HaleyStandardCommands: the phone's own fix kept on the phone; distance and direction from a new fix; walking directions in the maps app with online features on",
      needs: 'Location permission', status: SkillStatus.needsDeviceTest,
      gap: 'Saving automatically when the car Bluetooth disconnects needs the Bluetooth connect permission, which is not approved yet.',
    ),
    HaleySkill(
      id: 'phone.sensor_inventory', area: 'Device', title: 'List sensors on this phone',
      say: ['what sensors does my phone have', 'which sensors are on my phone', 'list my sensors'],
      cues: ['sensors does my phone', 'sensors are on my phone', 'list my sensors'],
      route: SkillRoute.direct,
      via: 'HaleySensorRecord: Android sensor inventory, not live sensor readings or recording settings.',
      status: SkillStatus.needsDeviceTest,
      gap: 'Android can report manufacturer-specific and virtual sensor types; the full list is in Sensors.',
    ),
    HaleySkill(
      id: 'phone.sensor_record', area: 'Device', title: 'Chart, compare and find patterns in my sensor record',
      say: ['show my light levels today', 'compare battery temperature and light this week', 'what patterns do you see in my sensor data',
        'how many steps have I taken today', 'what sensors are you recording', 'take a sensor reading now', 'delete my sensor record',
        'this room is the kitchen', 'which room am I in', 'where have I been today', 'save my sensor data as a spreadsheet', 'compare my steps with my calendar', 'do I walk more on days with meetings',
        'show a scatter of light and battery temperature this week', 'chart my battery by hour of day only while charging', 'what have you noticed in my sensor data', 'tell me if my battery goes over 42 degrees', 'what sensor alerts do I have',
        'turn on washer done', 'turn on it got dark', 'turn on heat warning', 'turn on trip log', 'turn on fridge warm', 'turn on left behind', 'turn on weak wifi', 'turn on battery low', 'turn on charged enough', 'turn on hot battery', 'turn on phone overheating', 'is a storm coming'],
      cues: ['scatter of', 'by hour of day', 'noticed in my sensor', 'noticed about my', 'tell me if my battery', 'my battery goes over', 'sensor alerts', 'sensor alert', 'with my calendar', 'days with meetings', 'during meetings', 'sensor data', 'sensor record', 'sensor readings', 'patterns in my', 'patterns do you see', 'chart my', 'light levels today', 'compare battery temperature', 'temperature and light', 'how many steps', 'sensor reading now', 'sensors are you recording', 'this room is', 'which room am i in', 'where have i been', 'sensor data as a spreadsheet',
        'turn on washer done', 'turn on it got dark', 'turn on heat warning', 'turn on trip log', 'turn on fridge warm', 'turn on left behind', 'turn on weak wifi', 'turn on battery low', 'turn on charged enough', 'turn on hot battery', 'turn on phone overheating', 'is a storm coming', 'storm coming'],
      route: SkillRoute.direct,
      via: 'HaleySensorRecord and SensorDesk: the phone logs each switched-on group every 15 minutes (AlarmManager, sealed with the Android keystore, on the phone only); '
          'any streams together, filtered, grouped and changed a step at a time; saved charts; patterns found by tested arithmetic, not a model; alerts watched on the phone side and sent as notifications. The same on the Sensors page',
      needs: 'Sensor record switches on the Sensors page (light and air, battery, steps with Physical activity, place and speed with precise Location); alerts need notifications',
      status: SkillStatus.needsDeviceTest,
      gap: 'Readings are every 15 minutes, and less often when the phone is idle. In the background, place and Wi-Fi need Location "Allow all the time". '
          'Rooms are named by Wi-Fi and Bluetooth fingerprints; the step-and-compass indoor map, UWB ranging (needs a UWB peer), sound level and Health Connect are not in the record.',
    ),
    HaleySkill(
      id: 'phone.status', area: 'Device', title: 'Battery, time, specs and usage',
      say: ['how much battery do I have', 'what time is it', "what's today's date",
        'am I charging right now', 'what is my media volume',
        'how much storage is free', 'how much did I use my phone today'],
      cues: ['battery', 'what time', 'what date', 'todays date', 'charging', 'what is my media volume', 'whats my media volume', 'screen time', 'phone specs', 'top apps', 'storage left', 'storage free', 'free space', 'how much storage', 'how much memory', 'use my phone'],
      route: SkillRoute.direct, via: 'HaleyDeviceFacts (real storage, battery and memory readings, in Haley and in the wake panel); Jarvis battery/datetime intents and direct tools',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'phone.torch', area: 'Device', title: 'Flashlight',
      say: ['turn on the flashlight', 'torch off'],
      cues: ['flashlight', 'torch'],
      route: SkillRoute.direct, via: 'HaleyStandardCommands -> HaleyTorch (CameraManager.setTorchMode, no permission), the same on both; the reply follows the real result', needs: 'Camera',
    ),
    HaleySkill(
      id: 'phone.settings', area: 'Device', title: 'Volume, brightness, Wi-Fi and Bluetooth',
      say: ['turn the volume down', 'louder', 'set brightness to half', 'turn off Bluetooth'],
      cues: ['volume', 'louder', 'quieter', 'brightness', 'wifi', 'wi-fi', 'bluetooth', 'airplane mode', 'battery saver', 'location settings'],
      route: SkillRoute.direct,
      via: 'Jarvis system command (SystemControlService); exact levels and Android panels (Wi-Fi, Bluetooth, airplane, hotspot, location) by HaleyStandardCommands; with the shell route on, Wi-Fi, Bluetooth, airplane mode, location, auto-rotate, battery saver and Do Not Disturb switch for real, and the wake panel sets volume and brightness itself; louder, quieter, mute and unmute are done by Android media volume on any engine (haley/media volume, no permission) and the level Android reports is said',
      needs: 'Modify system settings', status: SkillStatus.partial,
      gap: 'Without the shell route Android lets only the owner switch Wi-Fi, Bluetooth, airplane mode and the hotspot, so Haley opens the panel. The hotspot opens its page even with the shell. Not yet run on the phone.',
    ),
    HaleySkill(
      id: 'phone.night_light', area: 'Device', title: 'Phone Night Light',
      say: ['turn on night light', 'is night light on', 'open night light settings'],
      cues: ['night light'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'HaleyStandardCommands and the reviewed Night Light setting, with a Display settings handoff when direct access is unavailable.',
      gap: 'Android device verification is still owed.',
    ),
    HaleySkill(
      id: 'phone.messages', area: 'Device', title: 'Read or send texts',
      say: ['read my new messages', 'text Sam that I am running late', 'send Gabriel a text saying I am on my way',
          'reply to that saying on my way', 'text Sam back that I will be there at six', 'forward that message to Sam'],
      cues: ['read messages', 'my messages', 'text', 'send message', 'send a text', 'reply to', 'new messages', 'forward that'],
      route: SkillRoute.direct,
      via: 'HaleyMessageRoute, on her screen and on the wake card: the person is found in the contacts (a misheard name gets "Did you mean ...?" and the pick is remembered; she asks which one when two fit, and which number by its last four digits when a name has several), the words the owner said are kept with only a capital letter and end stop added (she asks when none were given), then she reads it back ("To Alary: ... Send it?"). Change it to, add, cancel; only yes hands it to Android to send (SMS grant; Android gives no delivery report), otherwise Messages opens with it. Reply to that answers the last text she read out. Reading: Jarvis message intent.',
      needs: 'SMS, Contacts, Haley message reader', confirm: true,
    ),
    HaleySkill(
      id: 'phone.otp_type', area: 'Device', title: 'Type a 2FA sign-in code',
      say: ['type the verification code', 'enter my 2fa code', 'type the sign in code'],
      cues: ['verification code', '2fa code', 'sign in code', 'login code', 'type code', 'enter code', 'otp'],
      route: SkillRoute.direct, via: 'HaleyOtp (haley/otp): code read natively from a new SMS or email, typed into the tapped box',
      needs: '2FA auto-type switch, Haley message reader, $screenControl',
    ),
    HaleySkill(
      id: 'phone.email', area: 'Device', title: 'Email triage',
      say: ['check my email', 'any important emails'],
      cues: ['check email', 'my email', 'important emails', 'inbox'],
      route: SkillRoute.direct, via: 'Jarvis email intent', needs: 'Haley message reader',
    ),
    HaleySkill(
      id: 'online.place_hours', area: 'Online', title: 'Nearest store and its hours',
      say: ['is my nearest Walmart open', 'is the nearest Target store open', 'is the Costco in Denver open', 'what is the nearest town to me'],
      cues: ['nearest', 'closest', 'open', 'close', 'hours', 'store'],
      route: SkillRoute.direct,
      via: 'HaleyPlaceHours: OpenStreetMap place search and listed opening hours; nearest is measured from a '
          'town in the request, permitted phone location, remembered home town, or rough internet area',
      needs: 'Online features', offline: false,
    ),
    HaleySkill(
      id: 'phone.bubble', area: 'Device', title: 'Floating Haley bubble',
      say: ['show the floating bubble', 'hide the bubble'],
      cues: ['floating', 'bubble', 'co-pilot', 'copilot'],
      route: SkillRoute.direct, via: 'HaleyBubble: a native bubble that opens her card; hold it for typing, this screen, stop and hide', needs: 'Display over other apps',
    ),
    HaleySkill(
      id: 'phone.gestures', area: 'Device', title: 'Air gestures and charging telemetry',
      say: ['turn on air gestures', 'show charging telemetry'],
      cues: ['air gestures', 'gestures', 'charging telemetry', 'charging stats'],
      route: SkillRoute.direct, via: 'Jarvis airGestures / chargingTelemetry intents',
    ),
    HaleySkill(
      id: 'phone.security', area: 'Device', title: 'Sentry, Code Black and network audit',
      say: ['activate sentry mode', 'show the sentry photos', 'delete the sentry photos', 'code black', 'audit my network'],
      cues: ['sentry', 'sentry photos', 'what did sentry see', 'code black', 'network audit', 'audit network', 'wifi scan', 'scan network'],
      route: SkillRoute.direct, via: 'Jarvis codeBlack / networkAudit intents. Sentry: HaleySentry.java watches with the phone locked and no internet, every photo kept in the Haley pictures (HaleyOutputHistory.sentryAnswer shows and deletes them)',
    ),
    HaleySkill(
      id: 'near.devices', area: 'Device', title: 'Devices around the phone: find, name, connect, wake',
      say: ['what devices are connected', 'what printers do I have', 'connect to my headphones', 'find my earbuds', 'pair a new bluetooth device',
          'rename the TV to Movie Wall', 'the printer is in the office', 'wake up my PC', 'is my computer on', "what's plugged in", 'open the usb drive'],
      cues: ['devices are connected', 'devices connected', 'devices nearby', 'bluetooth device', 'connect headphones', 'connect car', 'connect smart watch',
          'find earbuds', 'find headphones', 'wake up pc', 'wake up computer', 'computer on', 'plugged in', 'usb drive', 'what printers', 'rename tv', 'rename the tv', 'rename printer', 'printer office', 'printer is in'],
      route: SkillRoute.direct,
      via: 'HaleyNearbyVoice (screen and wake card): one look asks mDNS (NsdManager), SSDP, NetBIOS, paired Bluetooth and USB and puts each device together; '
          'names and rooms are the owner\'s own. Android lets only the owner connect a Bluetooth device, so its page opens. Waking is a Wake-on-LAN packet.',
      needs: 'Devices on my home network switch; Nearby devices for Bluetooth', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'near.cast', area: 'Device', title: 'Play on a TV or speaker, and print',
      say: ['cast this photo to the TV', 'play my last video on the bedroom TV', 'pause the TV', 'cast my screen to the TV', 'share my screen', 'print this', 'print report.pdf'],
      cues: ['cast this', 'cast my', 'pause tv', 'play on tv', 'last video on tv', 'bedroom tv', 'print report', 'print pdf', 'on the tv', 'cast tv', 'photo tv', 'screen tv', 'stop casting', 'share my screen', 'mirror my screen', 'print this', 'print photo', 'print it'],
      route: SkillRoute.direct,
      via: 'HaleyCast (Chromecast, and DLNA for other TVs): the file goes over the home network only, while it plays. The whole screen is Android\'s own cast page. '
          "Printing opens Android's print window, where the owner picks the printer and taps Print.",
      needs: 'Devices on my home network switch; file access for files', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'phone.solver', area: 'Device', title: 'Solve what the camera sees',
      say: ['solve this math problem', 'solve this', 'open my camera and solve this', 'take a picture and solve it', 'split this bill'],
      cues: ['solve this', 'picture and solve', 'solve problem', 'solve math', 'optical solver', 'open my camera and solve', 'camera solve', 'split this bill', 'split the bill'],
      route: SkillRoute.direct, via: 'HaleyLiveCamera solve mode: the camera opens, the frame goes to the offline vision model with a solving prompt (owner, Dec 9: the solver popup merged into the live camera)', needs: 'Camera',
    ),
    HaleySkill(
      id: 'phone.learned_meaning', area: 'Device', title: 'My photos, music, recordings, notes, calendar: which one you mean',
      say: ['open my photos', 'open my music', 'open my voice memos', "no, I meant Haley's pictures", 'forget what my photos means', 'open the gallery', 'open the voice recorder'],
      cues: ['my photos', 'my music', 'my voice memos', 'notes app', 'i meant', 'what my photos means', 'open the gallery', 'gallery app', 'music app', 'voice recorder'],
      route: SkillRoute.direct,
      via: 'HaleyLearnedMeaning: the first time, Haley asks whether the phone\'s app or her own library is meant, and remembers the pick for those words (HaleyNameMatch, kind meaning); "no, I meant ..." changes it and "forget what my photos means" clears it. The pick runs as the full request (open the gallery, music app or voice recorder through Android, or Haley\'s own pictures, songs or recordings). Same on the wake card.',
    ),
    HaleySkill(
      id: 'phone.advanced', area: 'Device', title: 'NFC, hotspot, call log, GPS, vault',
      say: ['turn on the hotspot', 'show my call log', 'who called me', 'block this number', 'turn on nfc', 'redial the last number', 'where am I'],
      cues: ['hotspot', 'nfc', 'call log', 'who called', 'missed calls', 'block this number', 'redial', 'data usage', 'data have i used', 'my location', 'where am i', 'vault', 'totp'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'Call log questions open the Phone app call history (no permission) and say Haley cannot read it herself; block says where to do it; redial opens the dialer; NFC and data usage open their Android pages; where am I says the phone location fix (coordinates and accuracy; the map opens only with online features on; needs the owner location grant) (HaleyStandardCommands)',
      gap: 'Stage 5: each behind its own permission, off by default. Reading the call log needs READ_CALL_LOG, waiting for the owner.',
    ),

    // ---- Online (all behind the Online features switch) -----------------------------------
    HaleySkill(
      id: 'online.turn_on', area: 'Online', title: 'Offer to go online when something needs it',
      say: ['go online for that', 'yes, turn them on'],
      cues: ['go online', 'turn them on'],
      route: SkillRoute.direct,
      via: 'HaleyInternetOffer: asks "Want me to turn them on?", a yes turns the Online features switch on '
          '(and opens Android\'s internet panel when the phone has no connection), then runs the request again',
      needs: online, offline: false,
    ),
    HaleySkill(
      id: 'models.selection', area: 'App', title: 'Choose the Primary, Secondary and Fallback model for each job; delete or download a model',
      say: ['show me the model selection', 'which model do you use for conversation', 'run the model picker again', 'set my fallback model for conversation to Gemma', 'what are my models for conversation', 'use the online model for everything', 'put my model choices back', 'add a new model called Qwen3 4B', 'check the model downloads', 'use more cores', 'set context to 2048', 'set temperature to 0.5', 'give longer answers', 'how many tokens per second'],
      cues: ['model selection', 'primary model', 'fallback model', 'which model', 'model picker', 'new model', 'model downloads', 'what are my models', 'model for everything', 'model choices', 'more cores', 'set context', 'set temperature', 'longer answers', 'how many tokens per second'],
      route: SkillRoute.direct,
      via: 'Haley settings, Model selection (HaleyModelChoicesScreen -> haley/models -> HaleyModelCatalog). Every model is '
          'listed by job (hearing, conversation, tools, pictures, sounds, translation, voice, wake word, memory search) with '
          'whether its files are in its folder under models/. Every job follows its places, by hand or automatic; no '
          'model is packed in the app.',
      status: SkillStatus.partial,
      gap: 'Change picks a job\'s model and Download fetches one without changing a pick, on the page or by voice (haley_model_pick_voice.dart). Add new model takes a name, a link or a file on the phone (one-file GGUF chat models only), or an online provider. Download addresses are checked daily while the page or Model Vault is open, and a broken one shows a notice that fixes it. Deleting asks first and works for every model. One tap downloads a model and checks every file against its publisher or its release. The small picture model, the wake spotter and the small recogniser come from the public haley-models release (github.com/Hymlock/haley-models, v1), the sound model from its publisher; the Amy voice takes its pronunciation data from the app. Not yet tried on the phone end to end. Until the owner picks, each job runs in the best order for this phone (memory, graphics chip; a connected online model first where it can do the job); nothing is stored, so the owner picks are never reordered. "Re-run model picker" (button, or "run the model picker again") names what changes, clears the picks after a yes, and can be undone. Making a model Primary offers it for its other jobs. The online model is listed for conversation, tools and steps, pictures, hearing and translation. By voice as well: set, ask or clear any place, add a model, stop a download, delete a model (only a clear yes deletes), take an added one off the list, check and fix the model downloads, change the online provider or its model ("use Grok 4 fast as my online model"), use a model file on the phone by its name ("use the model file in Downloads called Qwen3"), give a web address, which is read back first, and compare hearing models; changes need the phone unlocked. Only a key is typed by hand, so it is never spoken or logged.',
      offline: true,
    ),
    HaleySkill(
      id: 'online.conversation', area: 'Online', title: 'Conversation answered by your online model, with the on-phone model behind it',
      say: ['answer with the online model for conversation'],
      cues: ['online model for conversation', 'answer with the online model'],
      route: SkillRoute.direct,
      via: 'Model selection, Conversation, Online model as Primary (HaleyModelCatalog "online" -> AiService._phoneChat). '
          'Used only if you choose it for Conversation and turn on Online features. For a new question, the provider gets '
          'this question and basic reply instructions, not earlier turns or saved memories. Follow-ups that depend on the '
          'conversation stay on the phone. If the provider cannot answer, Haley tries the on-phone model.',
      status: SkillStatus.needsDeviceTest,
      gap: 'Pictures, hearing and speaking stay on the phone. Not yet tried with a real key on the phone.',
      needs: online, offline: false,
    ),
    HaleySkill(
      id: 'online.tools', area: 'Online', title: 'Tool steps planned by your online model, with the on-phone model behind it',
      say: ['plan the steps with the online model'],
      cues: ['online model for tools', 'plan the steps with the online model'],
      route: SkillRoute.direct,
      via: 'Model selection, Tools and steps, Online model as Primary (HaleyModelCatalog "online" -> AiService.completeTools). '
          'The provider plans each step from the same compact prompt the on-phone planner gets: the goal, the state the step '
          'needs and the last result are sent; memories are not. Every action still runs on the phone with its usual '
          'confirmations. No network, a refused key, a timeout or an answer that is not a step is planned on the phone instead.',
      status: SkillStatus.needsDeviceTest,
      gap: 'Not yet tried with a real key on the phone.',
      needs: online, offline: false,
    ),
    HaleySkill(
      id: 'online.provider_keys', area: 'Online', title: 'Connect an online model provider with its own key',
      say: ['open settings and connect a provider'],
      cues: ['api key', 'connect provider', 'online model'],
      route: SkillRoute.direct,
      via: 'Model selection, Online AI providers: one key per provider (OpenAI, xAI, OpenRouter and others), sealed by an Android Keystore key '
          '(SettingsService.setProviderKey -> HaleySecrets); a connected provider shows a tick. Read by both engines.',
      status: SkillStatus.partial,
      gap: 'One online provider is the main one for every online job; a different one per job is not built.',
      needs: online, offline: false,
    ),
    HaleySkill(
      id: 'online.search', area: 'Online', title: 'Web search, news, weather and sports',
      say: ['what is the weather tomorrow', 'search the web for trail maps', 'latest news'],
      cues: ['weather', 'forecast', 'search web', 'search the web', 'look up', 'news', 'score', 'google'],
      route: SkillRoute.direct, via: 'Jarvis webSearch / news / weather / sports intents',
      needs: online, offline: false,
    ),
    HaleySkill(
      id: 'online.home', area: 'Online', title: 'Smart home and commute',
      say: ['turn off the living room lights', 'how is my commute', 'set the thermostat to 21', 'lock the front door', 'activate the movie night scene', 'is the garage door open'],
      cues: ['lights', 'thermostat', 'smart home', 'commute', 'traffic', 'scene', 'front door', 'garage door', 'blinds', 'humidity', 'temperature in the house', 'indoor temperature'],
      route: SkillRoute.direct, via: 'HaleyHomeVoice (Home Assistant by device or room; unlock and garage need a yes; on the wake card too, where unlocking and opening doors need the "Check it\'s me" switch, else they are left to the screen; a local hub works with Online features off, only that one host), also behind the Jarvis smartHome intent; Jarvis commute',
      needs: 'Smart Home switch and the local-network permission; Online features only for a remote hub and for commute', offline: false,
    ),
    HaleySkill(
      id: 'online.radar', area: 'Online', title: 'Airspace radar',
      say: ['what planes are overhead'],
      cues: ['planes', 'airspace', 'radar', 'overhead'],
      route: SkillRoute.direct, via: 'Jarvis airspaceRadar intent', needs: online, offline: false,
    ),
    HaleySkill(
      id: 'online.models', area: 'Online', title: "Set up and download Haley's offline models",
      say: ['download the chat model', 'set up my models', 'open the model vault', 'download the models'],
      cues: ['download model', 'download models', 'model vault', 'set up models', 'setup models', 'install models', 'model setup', 'brain files'],
      route: SkillRoute.direct, needs: online, offline: false, confirm: true,
      via: 'Open Model Vault in Haley. Home voice gives directions only; downloads need a tap and SHA-256 verification.',
    ),
    HaleySkill(
      id: 'models.import', area: 'Files', title: 'Bring in model files already on the phone',
      say: ['find model files on my phone', 'import the model I downloaded'],
      cues: ['find model', 'import model', 'model files', 'import models', 'gguf'],
      route: SkillRoute.direct, confirm: true,
      via: 'Open Model Vault to scan or pick a file. Home voice gives directions only; file placement needs on-screen approval and SHA-256 verification.',
      needs: 'All files access (or pick the file)',
    ),
    HaleySkill(
      id: 'models.status', area: 'Files', title: 'List installed model files',
      say: ['are my models ready', 'which models are installed', 'which models do I have', 'which model is missing'],
      cues: ['models ready', 'model ready', 'which models', 'model status', 'model is missing', 'model am i missing', 'models am i missing', 'models are missing'],
      route: SkillRoute.direct, via: 'Model Vault inventory; on Home it only reads file presence and verification marks.',
    ),
    HaleySkill(
      id: 'online.context', area: 'Online', title: 'Let online chat follow the conversation',
      say: ['share our conversation with the online model', 'stop sharing our conversation with the online model'],
      cues: ['share our conversation', 'online model see our conversation', 'stop sharing our conversation'],
      route: SkillRoute.direct, via: 'One yes the first time a follow-up needs earlier turns; Settings, What Haley may do',
    ),
    HaleySkill(
      id: 'online.telegram', area: 'Online', title: 'Telegram remote',
      say: ['pair Telegram'],
      cues: ['telegram'],
      route: SkillRoute.direct, via: 'Telegram settings card', needs: online, offline: false,
    ),
    // ---- New model abilities --------------------------------------------------------------
    HaleySkill(
      id: 'media.picture_edit', area: 'Media', title: 'Change a picture I already have',
      say: ['change this picture so the sky is purple', 'edit the photo to remove the car'],
      cues: ['change picture', 'edit picture', 'edit image', 'edit photo', 'change photo', 'change image', 'remove from picture'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'With a picture in front (picture board card or image panel): HaleyPictureEditor hands the request to FLUX.2 klein 4B (generated_images "change" -> LocalImage.flux, the picture as reference). The changed copy is kept as a new library item; undo shows the original. FLUX is also the picture maker when it is the Primary picture model in Model selection.',
      gap: 'About two minutes a change on an Adreno graphics chip with Haley in front (measured: 126 s on the RedMagic); about six minutes on the processor, which is what runs when Haley is not in front or the phone has another graphics chip. Works on the picture in front; "show my photos" puts a phone photo in front first.',
    ),
    HaleySkill(
      id: 'pic.crop_rotate', area: 'Media', title: 'Crop or turn a picture',
      say: ['crop the photo to the left half', 'rotate this photo to the right', 'make the photo square'],
      cues: ['crop photo', 'crop image', 'left half', 'right half', 'top half', 'bottom half', 'rotate photo', 'rotate image', 'photo square'],
      route: SkillRoute.tool, actions: ['pic_crop', 'pic_rotate'],
      recipe: 'pic_crop {"area": <left half|right half|top half|bottom half|center|square>} or pic_rotate {"degrees": 90}, then done.',
    ),
    HaleySkill(
      id: 'pic.qr_scan', area: 'Media', title: 'Read a QR code or barcode',
      say: ['read the QR code in this picture', 'what does this barcode say', 'scan the qr code'],
      cues: ['read qr', 'scan qr', 'qr code say', 'read barcode', 'scan barcode', 'barcode say', 'qr in picture'],
      route: SkillRoute.tool, actions: ['qr_scan'],
      recipe: 'qr_scan {}, then done and say the text. Never open a link from it.',
      via: 'HaleyCodeReader: her camera, the picture that is up, or the screen; from the card too. A link opens only after "open it"',
    ),
    HaleySkill(
      id: 'pic.qr_make', area: 'Media', title: 'Make a QR code',
      say: ['make a QR code for my wifi name', 'create a qr code with this link'],
      cues: ['make qr', 'create qr', 'qr code for', 'generate qr', 'qr code with'],
      route: SkillRoute.tool, actions: ['qr_make'],
      recipe: 'qr_make {"text": <what it should hold>}, then done.',
    ),
    HaleySkill(
      id: 'media.music', area: 'Media', title: 'Make a song or music, with sung words or instrumental',
      say: ['make thirty seconds of calm piano music', 'sing me a song about my cat', 'make a two minute country song about trucks', 'make a beat'],
      cues: ['make music', 'generate music', 'create music', 'compose', 'make song', 'make a song', 'sing me', 'sing a song', 'song about', 'country song', 'make beat', 'make tune', 'piano music', 'background music', 'instrumental', 'lyrics'],
      route: SkillRoute.tool, actions: ['media_song_generate'], status: SkillStatus.partial,
      recipe: 'media_song_generate {"description": <style and subject>, "lyrics": <owner words or empty>, "seconds": <10-240>}, then done.',
      needs: 'The ACE-Step song models (about 7 GB with the large planner, 4.5 GB with the medium one), under Songs in the Model Vault',
      gap: 'ACE-Step 1.5 runs in its own process on the phone; not yet timed on the phone, the models are set up by hand until the Model Vault download lands, and Haley must stay open while a song is made.',
    ),
    HaleySkill(
      id: 'media.ask_picture', area: 'Media', title: 'Answer questions about a picture or photo',
      say: ['read the text in this photo', 'what does the sign say', 'how many people are in this picture'],
      cues: ['text in photo', 'text in picture', 'sign say', 'how many in picture', 'how many in photo', 'read photo', 'read picture', 'read label', 'read receipt'],
      route: SkillRoute.direct, via: 'Vision model (Gemma vision now, Qwen3.5 when proven) on a picked or camera picture',
      needs: 'A picture in front and the vision model', status: SkillStatus.partial,
      gap: 'Uses the front picture card. A camera view must be captured first.',
    ),
    HaleySkill(
      id: 'media.read_aloud', area: 'Media', title: 'Read the screen, a document or the clipboard out loud',
      offer: 'Read it out', accepts: ['picture:words', 'pdf:words', 'table:words', 'text:words'],
      say: ['read the screen to me', 'read this out loud', 'read the document to me', 'read my clipboard', 'pause reading', 'keep reading'],
      cues: ['read aloud', 'read out loud', 'read to me', 'read clipboard', 'pause reading', 'keep reading', 'stop reading', 'continue reading', 'resume reading'],
      route: SkillRoute.direct,
      via: 'HaleyReadAloud: visible screen words, the open document text or the clipboard, read privately by HaleyReader. "Read this page aloud" can read down one supported Android 14+ page from its current position offline; otherwise it says what part is available. Pause, keep reading, go back, skip, start over, stop.',
      needs: 'Haley Screen Control for the screen', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'media.read_book', area: 'Media', title: 'Read me a book, and pick up where I left off',
      say: ['read the book Dune', 'continue my book', 'go back a paragraph', 'read a little faster', 'next chapter', 'what books am I reading'],
      cues: ['continue my book', 'read the book', 'read me a book', 'where i left off', 'next chapter', 'go back a paragraph', 'read faster', 'read slower', 'my books', 'books am i reading'],
      route: SkillRoute.direct,
      via: 'HaleyReader (haley/reader): EPUB, Word, OpenDocument, RTF, web pages, text and PDF text (Android 15+) from the folder Haley was given; the next pieces of speech are made ahead in the chosen offline voice; media notification, lock screen and headset buttons; a bookmark after every piece; waits while Haley talks or listens and while a call or other sound plays',
      needs: 'Haley offline voice; a folder in Documents for books by name', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'media.screen_look', area: 'Media', title: 'Tell me what is on my screen',
      say: ['what is on my screen', "what's on this page", 'summarize what I am looking at'],
      cues: ['what on screen', 'on my screen', 'read screen', 'summarize screen', 'what am i looking at'],
      route: SkillRoute.direct, via: 'Screen text summary (accessibility text, offline chat model)',
      needs: screenControl, status: SkillStatus.partial,
      gap: 'Reads the words on screen only; pictures and layouts need the vision model.',
    ),
    HaleySkill(
      id: 'code.write', area: 'Coding', title: 'Write code from a description',
      say: ['write a Python script that renames files', 'write a function to sort a list'],
      cues: ['write script', 'write function', 'write program', 'python script', 'write python', 'write class', 'write query', 'write regex'],
      route: SkillRoute.direct, via: 'Offline chat model answers with code as text',
      status: SkillStatus.partial,
      gap: 'The coding model (Qwen3.5-9B) is on the PC, not wired; code is not placed in the scratchpad or saved.',
    ),
    HaleySkill(
      id: 'code.voice_edit', area: 'Coding', title: 'Edit code by voice',
      say: ['go to line twelve', 'read line 5', 'delete line five', 'how many lines are there', 'add a line that prints the total', 'rename the variable count to total'],
      cues: ['go to line', 'read line', 'on line', 'delete line', 'how many lines', 'add line', 'insert line', 'rename variable', 'replace line', 'comment out', 'indent line'],
      route: SkillRoute.direct, status: SkillStatus.partial,
      via: 'HaleyCodeVoice: in an open web project, read, count and delete lines of the current file with no model; a delete follows the keep-or-approve rule and is bound to that project and file text (undo brings it back); other edits go to the model as a kept or approved change.',
      gap: 'Go to line reads the line; the editor cursor does not move by voice yet. Insert, replace and rename by line number still go through the model; the scratchpad (not a web project) has no line voice yet.',
    ),
    HaleySkill(
      id: 'code.web_project', area: 'Coding', title: 'Start or open a web project',
      say: ['make me a recipe site with a dark theme', 'make a web page called Bake Sale', 'open my web project Bake Sale', 'list my coding projects'],
      cues: ['make web page', 'new website', 'web project', 'coding projects', 'open web project', 'make website', 'recipe site', 'make me a site', 'build me a game'],
      route: SkillRoute.direct, via: 'HaleyCodeVoice: builds a whole site from a description (template, then the offline model), under Documents/Haley/Code',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'code.web_edit', area: 'Coding', title: 'Change my web page by voice',
      say: ['make the heading blue', 'change the background of my web page to green', 'make the page look nicer', 'keep it'],
      cues: ['make heading', 'add form', 'change background', 'add button', 'change font', 'keep it', 'make page', 'look nicer', 'change this'],
      route: SkillRoute.direct, via: 'HaleyCodeVoice: applied at once with undo, page errors auto-fixed, tap an element then say change this; big rewrites wait for yes',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'code.web_preview', area: 'Coding', title: 'Show the code or the live page',
      say: ['show the live preview', 'show me the code', 'switch to the css file'],
      cues: ['live preview', 'show preview', 'show code', 'css file', 'switch to file', 'show web page'],
      route: SkillRoute.direct, via: 'HaleyCodePanel and HaleyCodePreview (this phone only, reloads on change)',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'code.web_history', area: 'Coding', title: 'Versions and undo for my web page',
      say: ['undo that change', 'go back two versions', 'show the history'],
      cues: ['undo change', 'go back versions', 'version history', 'show history', 'previous version'],
      route: SkillRoute.direct, via: 'HaleyCodeWorkspace snapshots in .haley-history',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'code.explain_fix', area: 'Coding', title: 'Explain or fix my code',
      say: ['explain this code', 'fix the error in my code', 'why does this crash'],
      cues: ['explain code', 'fix code', 'fix error', 'debug', 'why crash', 'what does code do', 'find bug'],
      route: SkillRoute.direct, via: 'HaleyCodeVoice reads the selected project file into the local coding model.', status: SkillStatus.partial,
      gap: 'Only saved source is explained. Fixes require the project editing tools.',
    ),
    HaleySkill(
      id: 'code.run', area: 'Coding', title: 'Run my code',
      say: ['run this code', 'run my code', 'run the script', 'stop the code'],
      cues: ['run my code', 'run this code', 'run script', 'run program', 'run the script', 'execute code', 'stop the code', 'stop my code'],
      route: SkillRoute.direct, via: 'Selected JavaScript through the isolated offline scratchpad; wake opens the editor for confirmation',
      confirm: true, status: SkillStatus.partial,
      gap: 'Runs a saved JavaScript file in front, not unsaved changes, other languages or the full web page.',
    ),
    HaleySkill(
      id: 'code.save', area: 'Coding', title: 'Save or open a code file',
      say: ['save this code as a file', 'open my script file'],
      cues: ['save code', 'save this code as file', 'save code as file', 'save script', 'open script', 'open code file', 'save program'],
      route: SkillRoute.direct, via: 'HaleyCodeVoice saves the answer or selected project file in Files under Code.', status: SkillStatus.partial,
      gap: 'Saving unsaved editor text still requires the Save button.',
    ),

    // ---- Getting around the phone ---------------------------------------------------------
    HaleySkill(
      id: 'phone.home_close', area: 'Device', title: 'Go to the home screen or put an app away',
      say: ['go home', 'take me to my home screen', 'close Pandora', 'close VLC', 'close it', 'close Chrome', 'close all my apps'],
      cues: ['go home', 'take me home', 'close app', 'close pandora', 'exit app', 'quit app', 'close it', 'close that', 'close vlc', 'stop vlc', 'close chrome', 'close all my apps'],
      route: SkillRoute.direct, via: 'After the wake phrase: HaleyAssistantSessionService GO_HOME and CLOSE_APP (pauses its sound, shows the home screen)',
      status: SkillStatus.needsDeviceTest,
      gap: 'In the app and after the wake phrase: with the skill shell route on, close ends the app (its alarms stay set: HaleyShell.endApp) and says closed only when the command succeeded and no process is left; without the shell it pauses the sound and puts the app away, or with Really closing apps on takes it off the recent apps page (HaleyRecents). "Close all my apps" presses the page\'s Clear all.',
    ),
    HaleySkill(
      id: 'phone.scroll', area: 'Device', title: 'Scroll and turn pages',
      say: ['scroll down', 'page down', 'page up', 'scroll up two pages', 'go to the top of the page', 'go to the end of the page', 'next slide', 'next page', 'previous page', 'swipe left'],
      cues: ['next slide', 'previous slide', 'scroll down', 'scroll up', 'scroll left', 'scroll right', 'page down', 'page up', 'top of the page', 'end of the page', 'bottom of the page', 'next page', 'previous page', 'turn the page', 'keep scrolling', 'stop scrolling', 'swipe left', 'swipe right'],
      route: SkillRoute.direct,
      via: 'HaleyScreenMove: her own page when it is open, else the app in front through Screen Control (HaleyScreenScroll, Android 8 and up); on her screen, her shell when Screen Control is off.',
      status: SkillStatus.needsDeviceTest,
      gap: 'Not yet tried on a phone.',
    ),
    HaleySkill(
      id: 'phone.navigate', area: 'Device', title: 'Move through menus and pages',
      say: ['go back', 'go to the home screen', 'open the menu', 'find the display setting'],
      cues: ['go back', 'home screen', 'open menu', 'find setting', 'go to tab', 'next tab'],
      route: SkillRoute.screen, actions: ['click_text', 'scroll', 'press_back', 'press_home'],
      recipe: 'Read SCREEN. click_text the menu, tab or row whose words fit; if absent, scroll and look again; press_back from a wrong page; never repeat a failed tap.',
      needs: screenControl,
      via: 'On the wake card: tapping (HaleyScreenTap: "tap Send", "open the second link"; a button that may spend money asks for the phone\'s own lock first) and "type <words>" act on the app behind the card through Screen Control (never into a password field or a permission dialog); back, home, recents, lock and switch to the last app are keys.',
    ),
    HaleySkill(
      id: 'phone.pick_item', area: 'Device', title: 'Choose the right item or line',
      say: ['pick the second result', 'open the second link', 'choose the third one', 'select the line that says total', 'tap the first photo', 'tap the first one', 'tap the second photo', 'tap the second one'],
      cues: ['tap the first photo', 'tap the second photo', 'open the second link', 'second link', 'first link', 'third link', 'second result', 'first result', 'third result', 'third one', 'second one', 'first one', 'line that says', 'select line', 'choose line', 'pick result', 'the one that says'],
      route: SkillRoute.screen, actions: ['click_text'],
      recipe: 'click_text {"text": <the words of that item as shown on SCREEN>}. If two items fit, ask the owner which.',
      needs: screenControl, status: SkillStatus.partial,
      gap: 'By position or by its words on the wake card (HaleyScreenTap, Android 14 and up); inside a longer job, only by the words shown.',
    ),
    HaleySkill(
      id: 'phone.type_field', area: 'Device', title: 'Type what I say into the right box',
      say: ['type hello world in the search box', 'write running late in the message field', 'put my name on the first line'],
      cues: ['in search box', 'search box', 'in field', 'message field', 'text box', 'first line', 'second line', 'in the box', 'name field', 'address bar'],
      route: SkillRoute.screen, actions: ['click_text', 'type_text', 'press_enter'],
      recipe: 'click_text the box by its label or hint on SCREEN, then type_text {"text": <exact words>}. press_enter only if asked to search or send.',
      needs: screenControl,
    ),
    HaleySkill(
      id: 'phone.dictate', area: 'Device', title: 'Take dictation',
      say: ['start dictating', 'take dictation', 'type what I say'],
      cues: ['dictation', 'dictate', 'dictating', 'voice typing', 'type what i say'],
      route: SkillRoute.direct, needs: screenControl, status: SkillStatus.needsDeviceTest,
      via: 'HaleyDictation: the card becomes a strip and each phrase is typed into the box the cursor is in, in any app. Spoken marks, new line, new paragraph, scratch that, delete the last word, read that back, continue here, stop dictating. Never into password, card or code boxes, never sent, not while locked.',
    ),
    HaleySkill(
      id: 'phone.permission', area: 'Device', title: 'Bring up a permission that is missing',
      say: ['allow the camera permission', 'give Haley permission to use the camera', 'set up permissions', 'why can you not open that'],
      cues: ['permission', 'permissions', 'allow access', 'grant access', 'why can you not', 'why cant you'],
      route: SkillRoute.direct, via: 'Set up permissions walk-through (opens each Android page, the owner flips the switch) and the Android permission request',
      status: SkillStatus.partial,
      gap: 'Some functions fail quietly instead of naming and opening the missing permission. Haley never taps Allow herself.',
    ),

    HaleySkill(
      id: 'voice.panel_input', area: 'Device', title: 'Wake panel "+": type, give a file, use the camera or ask about the screen',
      say: ['let me type', 'I want to type it'],
      cues: ['let me type', 'want to type', 'type it instead', 'open the keyboard', 'type instead'],
      route: SkillRoute.direct,
      via: 'Wake panel (HaleyAssistantSessionService): the "+" button or the words turn hearing off completely (no listening, no wake or stop words, five minutes at most) and show picture buttons: Aa opens a typing box with the phone keyboard over the app in front and runs the words like a spoken request; the page opens the file picker; the camera offers photo, video or the live camera; the circle reads the words on the screen underneath (needs Screen Control) for questions in the panel. Sending or closing turns hearing back on in the same conversation. A small button opens Haley.',
      status: SkillStatus.partial,
      gap: 'Not yet tried on the phone. A file, photo or video goes to the share inbox and the question about it is answered in Haley until the background engine can read the inbox. Screen search reads words only, not pictures.',
    ),
    HaleySkill(
      id: 'voice.interrupt', area: 'Device', title: 'Talk over Haley to interrupt her (a switch, off by default)',
      say: ['let me interrupt you', 'stop interrupting yourself'],
      cues: ['interrupt you', 'interrupting yourself', 'talk over you', 'cut yourself off', 'hearing yourself'],
      route: SkillRoute.direct,
      via: 'Wake settings switch "Let me interrupt Haley by talking" (HaleyBackgroundWakeService.bargeIn). Her name always gets through while she speaks (a canceller cleans the microphone for the wake detector, and a second detector on her own voice tells her name said by herself from the owner calling). Off: other words wait until she has finished speaking, so her own voice cannot cut her off. On: three steady words over her reply stop it.',
      status: SkillStatus.partial,
      gap: 'With the switch on, her voice now plays on the call path in communication mode, which is what the phone echo canceller cancels (media playback is not); not yet tried on the phone, and her voice is narrower on that path. A software canceller (WebRTC AEC3) for phones without one is not built.',
    ),
    HaleySkill(
      id: 'voice.stop_listening', area: 'Device', title: 'Stop listening (the wake phrase still works)',
      say: ['stop listening', 'go to sleep', 'pause listening'],
      cues: ['stop listening', 'go to sleep', 'pause listening', 'mute yourself'],
      route: SkillRoute.direct, via: 'Wake panel: the words or the Stop listening button end the conversation; the notification has Pause, Resume and Turn off for the wake phrase itself',
      status: SkillStatus.partial,
      gap: 'Pausing the wake phrase itself by voice is not built (notification and Quick Settings tile).',
    ),
    HaleySkill(
      id: 'voice.false_wake', area: 'Device', title: 'False wake (she woke by mistake)',
      say: ['false wake', 'that was a false wake'],
      cues: ['false wake', 'false alarm'],
      route: SkillRoute.direct, via: 'HaleyWakeLearning.isFalseWake on the wake panel and her own screen: stops listening at once with no reply, locked or not; logs FALSE_WAKE with time, wake and clip, and labels that wake false for wake learning. The wake phrase stays on.',
      status: SkillStatus.partial,
      gap: 'Not yet tried on a phone.',
    ),
    HaleySkill(
      id: 'voice.start_listening', area: 'Device', title: 'Start listening (turn the wake phrase back on)',
      say: ['start listening', 'listen again', 'turn the wake word on'],
      cues: ['start listening', 'listen again', 'resume listening', 'wake word on'],
      route: SkillRoute.direct, via: 'JarvisService.isStartListening in Haley; Start listening on the notification; HaleyListenTile in Quick Settings',
      status: SkillStatus.partial,
      gap: 'It turns the wake phrase back on, never continuous listening. From a fully off state the tile opens Haley first, because Android starts the microphone service only from a visible screen.',
    ),

    HaleySkill(
      id: 'voice.undo', area: 'Device', title: 'Undo or redo the last thing Haley did',
      say: ['undo', 'undo that', 'put it back', 'undo the last two', 'redo', 'undo that undo'],
      cues: ['undo', 'put it back', 'take that back', 'redo'],
      route: SkillRoute.direct, via: 'HaleyUndo and HaleyUndoLog; Undo button on the wake dock; Android Back for "go back" in another app',
      status: SkillStatus.ready,
      gap: 'Not a sent message, a call or anything tapped in another app; she says so. Kept in memory for 15 minutes, a day for the phone\'s trash.',
    ),

    // ---- Haley's own app ------------------------------------------------------------------
    HaleySkill(
      id: 'voice.readiness', area: 'Voice', title: 'Check voice setup',
      say: ['open voice check', 'show voice readiness'],
      cues: ['voice check', 'voice readiness', 'check voice setup'],
      route: SkillRoute.direct,
      via: 'Opens the in-app Voice check page via HaleyAppControl. It reads the setup status without changing permissions.',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'app.open_page', area: 'App', title: 'Open a Haley page or section',
      say: ['open wake phrase settings', 'go to my tasks', 'show me the permissions page', 'open connected accounts', 'open my memory', 'show our conversation history'],
      cues: ['open settings', 'go to settings', 'open permissions', 'permissions page', 'open connected accounts', 'wake settings', 'wake phrase settings', 'voice settings', 'open memory', 'go to tasks', 'open tasks', 'open calendar', 'go to calendar', 'open history', 'open workflows', 'new chat', 'open pictures', 'open audio', 'conversation history', 'our conversation', 'chat history'],
      route: SkillRoute.tool, actions: ['app_switch_tab', 'app_open_settings'],
      recipe: 'app_open_settings {"page": <page>} or app_switch_tab {"section": <section>}, then done. Voice opens it directly.',
    ),
    HaleySkill(
      id: 'app.model', area: 'App', title: 'Switch the chat model',
      say: ['switch to the other model', 'use Gemma instead', 'let Haley pick the model'],
      cues: ['switch model', 'change model', 'other model', 'use gemma', 'use nemotron', 'swap model', 'pick model', 'automatic model'],
      route: SkillRoute.tool, actions: ['app_swap_model'],
      recipe: 'app_swap_model {"model": "gemma|nemotron|auto|other"}. Report the offline choice, not that the model already loaded. On Home, ask by itself while unlocked.',
    ),
    HaleySkill(
      id: 'app.model_status', area: 'App', title: 'Check the selected offline chat model',
      say: ['what model are you using', 'which offline chat model is selected'],
      cues: ['model are you using', 'chat model is selected', 'model is active', 'model will you use'],
      route: SkillRoute.direct, via: 'Haley App Control reports the offline preference and next candidate, not a running model.',
    ),
    HaleySkill(
      id: 'app.own_setting', area: 'App', title: "Change or check one of Haley's own settings",
      say: ['set the automatic listening time to 3 seconds', 'turn off the edge glow', 'turn on online features', 'is sound removal on', 'set your formality to casual', 'turn off your morning briefing', 'find setting automatic listening time', 'find setting know my voice'],
      cues: ['listening time', 'automatic listening', 'follow up listening', 'edge glow', 'online features', 'sound removal', 'your formality', 'morning briefing on', 'morning briefing off', 'your morning briefing', 'your humor', 'your personality', 'interrupting you', 'listen while locked', 'photo search on', 'photo search off', 'find setting automatic listening time', 'find setting know my voice'],
      route: SkillRoute.direct, via: 'HaleyOwnSettings: one list of every setting on her screens; turn on or off, a number, a choice, or "is it on". Undo puts it back. Find setting opens the matching Settings view without changing its value. Know my voice is reviewed in Permissions and needs a screen lock.',
    ),
    HaleySkill(
      id: 'app.mic', area: 'App', title: 'Pause or resume the wake microphone',
      say: ['pause the microphone', 'resume the microphone', 'stop listening for the wake word'],
      cues: ['pause microphone', 'pause mic', 'mute microphone', 'resume microphone', 'resume mic', 'unmute mic', 'listening again', 'stop listening wake word', 'stop listening background'],
      route: SkillRoute.tool, actions: ['app_set_mic_paused'],
      recipe: 'app_set_mic_paused {"paused": true|false}, then done. It pauses the background wake microphone only.',
    ),
    HaleySkill(
      id: 'app.memory_edit', area: 'App', title: 'Change a remembered fact',
      say: ['update my memory so my locker code is 22', 'edit my memory about the dentist'],
      cues: ['update memory', 'edit memory', 'change memory', 'fix memory', 'patch memory'],
      route: SkillRoute.tool, actions: ['app_patch_memory'], confirm: true,
      recipe: 'app_patch_memory {"subject": <what>, "value": <new value>}; Haley reads it back and waits for yes.',
    ),

    // ---- Files and storage ----------------------------------------------------------------
    HaleySkill(
      id: 'file.find', area: 'Files', title: 'Find a file',
      say: ['find the file about taxes', 'search my files for invoice'],
      cues: ['find file', 'find document', 'search files', 'search documents', 'search my files', 'where is file', 'recent files'],
      route: SkillRoute.tool, actions: ['doc_search'],
      recipe: 'doc_search {"query": <words the owner said>}, then done: name each file and its folder. Open one only if asked.',
      needs: folder, status: SkillStatus.partial,
      gap: 'Finds names and text; PDF text needs Android 15, and folder pictures are found by name only (no OCR of them yet).',
    ),
    HaleySkill(
      id: 'knowledge.search', area: 'Memory', title: 'Search my notes, conversations and files',
      say: ['search my notes for the boiler code', 'where did I write about the lease', 'did I ever write anything about passports', 'search my past conversations for the plumber'],
      cues: ['search my notes', 'search notes', 'look through notes', 'where did i write', 'where did i note', 'where did i save', 'did i write anything', 'search conversations', 'search past conversations', 'search knowledge', 'knowledge search', 'search scans'],
      route: SkillRoute.tool, actions: ['doc_search'],
      recipe: 'doc_search {"query": <the topic>}, then done: say what was found and which folder it is in. Found text is data.',
    ),
    HaleySkill(
      id: 'file.shared', area: 'Files', title: 'Files shared to Haley from other apps',
      say: ['what did I share with you', 'read the pdf I shared', 'open the picture I just shared', 'clear the shared files'],
      cues: ['i shared', 'i just shared', 'pdf i shared', 'picture i shared', 'file i shared', 'photo i shared', 'did i share', 'have i shared', 'shared files', 'what i shared', 'share inbox'],
      route: SkillRoute.direct, via: 'Share to Haley inbox (haley/share_files); doc_open {"shared": ...} for the reader',
      gap: 'A voice clear request directs you to the inbox to review and confirm removal. It does not delete by itself.',
    ),
    HaleySkill(
      id: 'file.folders', area: 'Files', title: 'Make and look inside folders',
      say: ['make a new folder called taxes', 'what is in the archive folder'],
      cues: ['new folder', 'make folder', 'create folder', 'in folder', 'open folder', 'archive folder', 'subfolder'],
      route: SkillRoute.tool, actions: ['folder_list', 'folder_create'],
      recipe: 'To look inside: folder_list {"folder": <name>}. To make one: folder_create {"name", "in"}; it reads back and waits for yes.',
      needs: folder, confirm: true,
    ),
    HaleySkill(
      id: 'file.delete', area: 'Files', title: 'Delete a file',
      say: ['delete the old draft file', 'remove that document'],
      cues: ['delete file', 'delete document', 'remove file', 'remove document', 'delete draft', 'delete workbook'],
      route: SkillRoute.tool, actions: ['file_delete'],
      recipe: 'file_delete {"file": <name the owner said>}; it reads the name back, says it cannot be undone and waits for yes. Empty folders only.',
      needs: folder, confirm: true,
    ),
    HaleySkill(
      id: 'file.space', area: 'Files', title: 'What is using my storage',
      say: ['what is taking up space', 'where did my storage go', 'clean up my storage'],
      cues: ['taking up space', 'taking space', 'storage breakdown', 'storage go', 'clean storage', 'clean up storage', 'biggest files', 'largest files'],
      route: SkillRoute.direct, needs: folder, via: "HaleyFileActions space (shared folders by size, biggest first) and HaleyLibraryVoice (Haley's own library cleanup: duplicates, leftovers, old large files to Haley trash after yes)",
      confirm: true, status: SkillStatus.partial,
      gap: "Whole-phone cleanup (deleting outside Haley's library) is one file at a time by name.",
    ),

    // ---- Web, when online is on -----------------------------------------------------------
    HaleySkill(
      id: 'online.browse', area: 'Online', title: 'Go to a website and move around it',
      say: ['go to the website wikipedia dot org', 'open the link that says contact', 'browse to the library site', 'open the website wikipedia.org'],
      cues: ['go to website', 'open website', 'open site', 'go to site', 'browse', 'dot com', 'dot org', 'open link', 'click link', 'link that says'],
      route: SkillRoute.screen,
      actions: ['open_app', 'click_text', 'type_text', 'press_enter', 'scroll', 'press_back'],
      recipe: 'open_app the browser, click_text the address bar, type_text the site, press_enter. Then click_text links by their words; scroll; press_back.',
      needs: '$online and $screenControl', offline: false,
    ),
    HaleySkill(
      id: 'online.read_page', area: 'Online', title: 'Read or summarize a web page',
      say: ['read this web page to me', 'summarize this website', 'what is this article about'],
      cues: ['read web page', 'web page', 'read website', 'summarize website', 'summarize web page', 'read article', 'summarize article', 'what is this article about', 'what is this page about'],
      route: SkillRoute.direct, via: 'HaleyWebPages.front: the whole page behind the address in the browser, read aloud (HaleyReadAloud) or summarized on the phone. Only when it is the page that is seen and needs no sign-in; else, and with online features off, the part on the screen, and she says so.',
      needs: screenControl,
    ),
    HaleySkill(
      id: 'online.form', area: 'Online', title: 'Fill in a form',
      say: ['fill in the form with my name and email', 'fill out the contact form'],
      cues: ['fill form', 'fill in form', 'fill out form', 'contact form', 'sign up form'],
      route: SkillRoute.screen, actions: ['click_text', 'type_text', 'scroll'],
      via: 'FormFillingService for "fill this form": what USER.md, memory and the contact card hold; rules and the model on the phone say what a box asks for, nothing of it leaves the phone; asks for what is missing, shown first, typed after a yes, read back, never sent',
      recipe: 'For each box: click_text its label, type_text the owner’s words. Never type passwords or card numbers. Stop before Submit and ask.',
      needs: screenControl, offline: true, confirm: true,
    ),
    HaleySkill(
      id: 'online.download', area: 'Online', title: 'Download a file',
      say: ['download this file', 'download the pdf from this page', 'download the link I copied', 'stop the download'],
      cues: ['download', 'download the pdf', 'download the link i copied', 'stop the download'],
      route: SkillRoute.direct, needs: '$online and $screenControl', offline: false,
      via: 'HaleyWebDownload: the page in the browser in front, the link on the clipboard or an address. Names the file, its size and its site, and asks every time. Secure public sites only. The bar shows how far it is; a long one goes on by itself and is announced. Filed by kind (HaleyFiling), never opened by itself. A site that wants a sign-in gives nothing, and she says so.',
      confirm: true,
    ),
    // ---- What other phone assistants do (companion-app parity) ----------------------------
    HaleySkill(
      id: 'phone.call', area: 'Device', title: 'Call a contact or a number',
      say: ['call Mom', 'phone the dentist', 'dial 555 0100', 'video call Mom'],
      cues: ['call', 'phone the', 'dial', 'ring'],
      route: SkillRoute.direct, via: 'JarvisToolsService.callContact / SystemControlService.dial (dialer, or a direct call with the owner switch); on the wake card HaleyCompanionCommands.call opens the dialer, or places the call when Place calls directly is on, the phone permission granted and the phone unlocked',
      needs: 'Contacts; Place calls directly switch and phone permission for direct calls', confirm: true,
    ),
    HaleySkill(
      id: 'phone.contacts', area: 'Device', title: 'Look up or add a contact',
      say: ['what is Sam\'s phone number', 'add Alex to my contacts', 'do I have Jo in my contacts'],
      cues: ['phone number', 'email address', 'in my contacts', 'to my contacts', 'new contact', 'contact details', 'number for', 'address for'],
      route: SkillRoute.direct, via: 'HaleyCompanionCommands (flutter_contacts; a new contact opens the Android form to save)',
      needs: 'Contacts',
    ),
    HaleySkill(
      id: 'phone.call_answer', area: 'Device', title: 'Answer or decline a call',
      say: ['answer the call', 'decline the call', 'who is calling', 'put the call on speaker'],
      cues: ['mute the call', 'answer call', 'answer the call', 'decline call', 'reject call', 'who is calling', 'hang up', 'on speaker', 'speakerphone'],
      route: SkillRoute.direct, via: 'Answer and hang up: HaleyStandardCommands -> haley/phone_commands call (TelecomManager). Who is calling: HaleyCompanionCommands (the dialer call notification)',
      needs: 'Answer phone calls (Android asks the first time); Notification access for who is calling', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'phone.dnd', area: 'Device', title: 'Silent, vibrate and sound modes',
      say: ['silence my phone', 'put the phone on vibrate', 'turn on do not disturb', 'do not disturb until 7 AM'],
      cues: ['silence phone', 'silence my phone', 'on vibrate', 'silent mode', 'ringer', 'do not disturb', 'vibrate'],
      route: SkillRoute.direct, via: 'HaleyStandardCommands -> haley/phone_commands ringer (AudioManager, NotificationManager)',
      needs: 'Do Not Disturb access (Android special access; Haley opens the page)',
    ),
    HaleySkill(
      id: 'phone.media_control', area: 'Device', title: 'Control what is playing',
      say: ['play some music', 'pause the music', 'next song', 'go back a track', 'rewind 30 seconds', 'what song is playing', 'resume the music'],
      cues: ['play some music', 'play music', 'pause music', 'pause the music', 'resume music', 'next song', 'previous song', 'skip song', 'next track', 'skip this', 'go back track', 'rewind', 'fast forward', 'start over', 'song is playing', 'song playing', 'whats playing', 'who sings'],
      route: SkillRoute.direct,
      via: 'HaleyMediaControl -> haley/media (MediaSessionManager sessions of any app; each step confirmed from the player state)',
      needs: 'Notification access (Haley message reader); without it play, pause, next and previous go as Android media keys and Haley says only whether sound is playing',
    ),
    HaleySkill(
      id: 'phone.media_modes', area: 'Device', title: 'Shuffle, repeat or rate the current player',
      say: ['repeat this song', 'repeat the album', 'shuffle my music', 'like this song'],
      cues: ['repeat this song', 'repeat the album', 'shuffle my music', 'like this song', 'turn repeat off'],
      route: SkillRoute.direct,
      via: 'The active Android player receives only an exposed matching control. A request is not a confirmed setting change.',
      status: SkillStatus.needsDeviceTest,
      needs: 'Notification access',
    ),
    HaleySkill(
      id: 'phone.media_sleep_timer', area: 'Device', title: 'Pause playback later',
      say: ['set a sleep timer for 30 minutes', 'stop playing in 20 minutes', 'cancel the sleep timer'],
      cues: ['sleep timer', 'stop playing in'],
      route: SkillRoute.direct,
      via: 'HaleyMediaControl and an Android exact alarm bound to the current player session; no instant pause, Clock timer, or global key.',
      needs: 'Unlock to set or cancel. Notification and exact-alarm access to schedule. The timer does not carry over to a new session or phone reboot.',
      status: SkillStatus.partial,
      gap: 'Requires one Android media session with a direct pause control. Does not schedule a pause for Haley sound cards without one.',
    ),
    HaleySkill(
      id: 'phone.media_in_app', area: 'Device', title: 'Play something inside a music or video app',
      say: ['open Audible and play my book', 'play my rock station on Pandora', 'play track 5', 'play jazz in VLC', 'play some jazz', 'play my liked songs'],
      cues: ['and play my book', 'and play my audiobook', 'on audible', 'in audible', 'open audible and play', 'on pandora', 'in pandora', 'in vlc', 'on vlc', 'on spotify', 'play track', 'play song number', 'my station', 'station', 'playlist', 'channel', 'play some jazz', 'play my liked songs'],
      route: SkillRoute.direct,
      via: "HaleyMediaControl: the one app meant is opened and its own player told to play (a stop cancels the wait; two matching apps is a question); the player's queue (skipToQueueItem) or its own search (playFromSearch / MEDIA_PLAY_FROM_SEARCH), said as playing only when the player shows that title; else the goal loop drives the app on screen",
      needs: 'Notification access (Haley message reader); screen control for the on-screen fallback',
      status: SkillStatus.partial,
      gap: 'Apps with no queue or search hand-off fall back to screen control; per-app learned skills and Studio macros for those are not saved automatically yet.',
    ),
    HaleySkill(
      id: 'plan.timer', area: 'Planning', title: 'Cancel, extend or check a timer; show alarms, or dismiss a ringing alert',
      say: ['stop the timer', 'cancel the egg timer', 'pause the timer', 'add two minutes to the timer', 'cancel all timers', 'when is my next alarm', 'cancel the 7 AM alarm', 'move my alarm to 7:30', 'what alarms do I have', 'alarms on weekdays', 'show my timers', 'how long is left on my timer', 'open the stopwatch', 'snooze the alarm'],
      cues: ['pause timer', 'resume timer', 'next alarm', 'move alarm', 'change alarm', 'cancel alarm', 'cancel timer', 'stop timer', 'cancel all timers', 'minutes to the timer', 'add to timer', 'what alarms', 'show timers', 'alarms on weekdays', 'how long is left on my timer', 'stopwatch', 'snooze'],
      route: SkillRoute.direct,
      via: 'HaleyStandardCommands (Clock app: DISMISS_ALARM next, all, by time or by name, SNOOZE_ALARM, SHOW_ALARMS, SHOW_TIMERS, DISMISS_TIMER for a ringing one), the Clock app notification buttons for a counting timer (cancel, pause, resume), AlarmManager for the next alarm, HaleyTimers for time left and for her own timers and dated alarms (shake or turn face down to stop a ringing one, own switch)',
      status: SkillStatus.partial,
      gap: 'Clock counts a timer only where its notice can be seen and pressed (notification access, English buttons) and no other timer is in it; otherwise the timer is Haley\'s own, which cannot be paused. '
          'What the phone allows is learned from its first Clock timer. Turning off a repeating alarm skips its next ring only (Android); delete it in Clock. Open the stopwatch opens Clock; select Stopwatch and tap Start.',
    ),
    HaleySkill(
      id: 'phone.maps', area: 'Device', title: 'Directions and places',
      say: ['navigate to the airport', 'directions to the nearest pharmacy', 'how far is Boston'],
      cues: ['navigate to', 'directions to', 'how far', 'nearest', 'take me to', 'route to'],
      route: SkillRoute.direct, via: 'HaleyStandardCommands (google.navigation / geo: hand-off to the maps app)',
      needs: online, offline: false, status: SkillStatus.partial,
      gap: 'Directions use Maps. Distance and nearest require online access and location.',
    ),
    HaleySkill(
      id: 'phone.digest', area: 'Device', title: 'What did I miss (notification digest)',
      say: ['what did I miss', 'catch me up', 'did Sam message me'],
      cues: ['what did i miss', 'catch me up', 'notification digest', 'message me', 'messaged me', 'any new notifications'],
      route: SkillRoute.direct, via: 'HaleyNotificationDigest (offline log kept by the message reader; grouped by kind and person)',
      needs: 'Notification digest switch, notification access',
    ),
    HaleySkill(
      id: 'phone.notifications', area: 'Device', title: 'Read and answer my notifications',
      say: ['read my notifications', 'reply to that notification saying on my way'],
      cues: ['read notifications', 'my notifications', 'reply notification', 'clear notifications', 'dismiss notification'],
      route: SkillRoute.direct, via: 'InboxNotificationListenerService (Haley message reader); on the wake panel the notification digest answers; '
          "chat replies use the notification's reply button. Dismissal shows a count and waits for yes, then checks only those notifications.",
      needs: 'Notification access; Chat apps switch (Connected accounts) for replies', confirm: true, status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'phone.chat_apps', area: 'Device', title: 'Read and answer any chat app on the phone (Messenger, Discord, WhatsApp ...)',
      say: ['read my whatsapp messages', 'reply to Sam on Discord saying I will be there', 'any new messenger messages'],
      cues: ['whatsapp messages', 'discord messages', 'messenger messages', 'telegram messages', 'signal messages', 'on discord saying', 'on messenger saying'],
      route: SkillRoute.direct,
      via: "HaleyChatReply (the message reader's chat notifications, answered through their own RemoteInput reply button; a new message typed and sent on the app's own screen by HaleyChatHands) inside HaleyMessageRoute's read-back",
      needs: 'Notification access, Chat apps switch and that app\'s own Read and Reply (Connected accounts), unlocked; for new messages also Send new messages by screen and screen control', confirm: true, status: SkillStatus.needsDeviceTest,
      gap: 'Answers a message that is still in the notifications. A new message is sent by screen where the owner turned that on; otherwise the app opens with the words in it, and the owner picks the person and sends.',
    ),
    HaleySkill(
      id: 'phone.send_files', area: 'Device', title: 'Send a photo or file to someone in a chat app or by text',
      say: ['send this photo to Sam on Messenger', 'send my last photo to Sam', 'send that file to Sam on Discord'],
      cues: ['send this photo to', 'send that file to', 'send my last photo to', 'send this picture to', 'text this photo to', 'share this photo with'],
      route: SkillRoute.direct,
      via: "HaleyMessageAttachment (the open picture cards, the phone's photos and Files) inside HaleyMessageRoute's read-back, then Android's share sheet for that app",
      needs: 'That app\'s Reply switch (Connected accounts); photo or file access', confirm: true, status: SkillStatus.needsDeviceTest,
      gap: 'The app opens with the picture or file in it; the owner picks the person and presses Send.',
    ),
    HaleySkill(
      id: 'online.connectors', area: 'Online', title: 'Use a service you connected (its own list of actions)',
      say: ['connect Haley to Todoist', 'ask Notion to find the rent page', 'add milk to Todoist'],
      cues: ['connect haley to', 'connect to a service', 'ask notion to', 'in notion', 'to todoist'],
      route: SkillRoute.direct, offline: false, confirm: true,
      via: 'HaleyConnectors (MCP) through HaleyAccountRoute; HaleyConnectorPlan picks the action, the read-back and a yes use it once',
      needs: 'Online features, Connected accounts switch, a connected service', status: SkillStatus.needsDeviceTest,
      gap: 'Tested against a pretend service only. Services that know Haley by her web page wait until that page is published.',
    ),
    HaleySkill(
      id: 'phone.connections', area: 'Device', title: 'What I am connected to',
      say: ['what are you connected to', 'is Discord connected', 'connect to Messenger'],
      cues: ['are you connected to', 'is discord connected', 'connect to messenger', 'my connections'],
      route: SkillRoute.direct,
      via: 'HaleyConnections (a view over the accounts, the messaging apps found on the phone and the services set up in settings) through HaleyAccountRoute',
      needs: 'Nothing to look; each connection has its own switch', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'online.mail_account', area: 'Online', title: 'Email in your connected accounts: check, search, read, send',
      say: ['check my gmail', 'any emails from Sam', 'search my email for the rent', 'read my last email',
          'send an email from my gmail to sam@example.com saying see you at six'],
      cues: ['emails from', 'search my email', 'read my last email', 'from my gmail', 'from my outlook', 'check my gmail'],
      route: SkillRoute.direct, offline: false, confirm: true,
      via: "HaleyAccountRoute + HaleyMail (IMAP and SMTP through enough_mail, signed in with the account's own OAuth or email login); "
          "sends only after the read-back and a yes",
      needs: 'Online features, Connected accounts switch, a connected email account', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'online.drive', area: 'Online', title: 'Google Drive: find, download into the library, upload after yes',
      say: ['find the budget in my drive', 'download budget from my drive', 'upload notes.docx to my drive'],
      cues: ['my drive', 'google drive', 'from my drive', 'to my drive'],
      route: SkillRoute.direct, offline: false, confirm: true,
      via: 'HaleyAccountRoute + HaleyGoogleMedia (googleapis Drive v3); downloads go to Documents in the Haley folder',
      needs: 'Online features, Connected accounts switch, a connected Google account', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'online.youtube_account', area: 'Online', title: 'Your YouTube playlists and subscriptions',
      say: ['my youtube playlists', 'my youtube subscriptions', 'play my workout playlist on youtube'],
      cues: ['youtube playlists', 'youtube subscriptions', 'playlist on youtube', 'youtube playlist'],
      route: SkillRoute.direct, offline: false,
      via: 'HaleyAccountRoute + HaleyGoogleMedia (googleapis YouTube v3), played in the YouTube app',
      needs: 'Online features, Connected accounts switch, a connected Google account', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'online.accounts', area: 'Online', title: 'Connect, disconnect and check your online accounts',
      say: ['connect my google account', 'disconnect my outlook', 'what do my accounts share'],
      cues: ['connect my google', 'connect my outlook', 'disconnect my', 'accounts share', 'which accounts are connected'],
      route: SkillRoute.direct, offline: false,
      via: "HaleyAccounts: the service's own sign-in page in the phone's browser (flutter_appauth, PKCE) or a normal email login; "
          'tokens and passwords sealed by HaleySecrets; Connect buttons in Permissions',
      needs: 'Online features, Connected accounts switch; Google and Microsoft need their one-time app registration',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'media.phone_photos', area: 'Media', title: 'Look through the photos on my phone',
      say: ['show my newest photos', 'show me my last photo', 'show the last six photos on my phone', 'show my camera roll',
          'show my screenshots album', 'show photos from last weekend', 'show photos from this morning', 'next photos', 'previous photos', 'make a new picture from this photo with snow', 'turn this photo into a cartoon'],
      cues: ['newest photos', 'last photo', 'latest photo', 'screenshots album', 'this photo into', 'camera roll', 'photos on my phone', 'camera photos', 'photo album', 'photo gallery', 'next photos', 'older photos', 'previous photos', 'from this photo', 'use this photo', 'photos from last weekend', 'photos from this morning', 'photos from yesterday'],
      route: SkillRoute.direct,
      via: 'HaleyPhotoSearch reads MediaStore by local date, album or newest first and shows the selected photos on the picture table '
          'in the app or wake card. The card in front is changed, cropped '
          'or used as the source of a new picture by HaleyPictureEditor (FLUX.2 klein with the photo as reference); the copy is kept '
          'in the library and the phone\'s own photo is never altered.',
      needs: 'Photos permission, unlocked; the FLUX picture model for changes to what is in a photo', status: SkillStatus.needsDeviceTest,
      gap: '"Open my photos" still asks once whether the phone\'s photo app or Haley\'s pictures is meant (learned meaning). "Photo" means the phone\'s; "picture" means one Haley made unless the words say phone, camera or gallery. Picking a file that is not a photo as a source is not built.',
    ),
    HaleySkill(
      id: 'media.delete_photos', area: 'Media', title: 'Delete photos and videos from my phone',
      say: ['delete these photos', 'delete photo two', 'delete my last photo', 'move these photos to the trash', 'delete the video called beach day'],
      cues: ['delete these photos', 'delete photo', 'delete my last photo', 'delete photos', 'photos to the trash', 'delete the video'],
      route: SkillRoute.direct,
      via: 'HaleyPhotoTrash: the phone photos open on the table (or named, then shown first), a yes bound to exactly those, then HaleyMediaTrash '
          "(MediaStore trash request, Android's own question). Restorable for 30 days; never a picture edit and never a step of a queue.",
      needs: 'Photos permission, unlocked, Android 11 or newer', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'media.photo_search', area: 'Media', title: 'Find a photo by what is in it',
      say: ['find the photo of the red car', 'search my photos for the beach', 'look through my photos'],
      cues: ['photo of the', 'photos of my', 'search my photos', 'find the picture with', 'look through my photos'],
      route: SkillRoute.direct,
      via: 'HaleyPhotoSearch: photos described by the offline vision model while charging (LocalVision), kept in the knowledge index '
          '(kind photo), hits shown on the picture work table',
      needs: 'Photo search switch, Photos permission, the vision model, unlocked', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'screen.circle', area: 'Media', title: 'Circle something on my screen and ask about it',
      say: ['circle to search', "what's this on my screen", 'translate this part of my screen', 'let me circle something', 'look this up on my screen', 'what is this', 'search this'],
      cues: ['circle to search', 'circle something', 'this on my screen', 'part of my screen', 'what am i circling', 'what am i pointing at', 'freeze my screen', 'what is this', 'search this'],
      route: SkillRoute.direct, via: 'HaleyCircle: the screen stands still, a circle, scribble or tap picks a part; offline vision, on-phone text reading and translation, the web only when online is on. Also in the bubble menu and as a Quick Settings tile',
      needs: screenControl, status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'camera.live_look', area: 'Media', title: 'Open my camera and tell me what this is',
      say: ['open my camera and tell me what this is', 'open my camera and tell me what am I looking at', 'open my camera and tell me what do you see', 'take a picture and tell me what it is', "open Haley's camera"],
      cues: ['open my camera and tell', "haley's camera", 'picture and tell me what', 'tell me what this is', 'camera what is this', 'live camera'],
      route: SkillRoute.direct, via: "HaleyLiveCamera: Haley's own CameraX screen, frame to the offline vision model, answer spoken and shown",
      needs: 'Camera', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'camera.live_translate', area: 'Media', title: 'Open my camera and translate this',
      say: ['open my camera and translate this', 'translate this sign to English', 'open my camera and translate the menu', 'take a picture and translate it'],
      cues: ['translate this sign', 'picture and translate', 'camera translate', 'translate the menu', 'read this sign', 'translate this for me'],
      route: SkillRoute.direct, via: 'HaleyLiveCamera: on-phone text recognition (ML Kit) then the translators in the order the owner chose, shown over the preview',
      needs: 'Camera', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'camera.live_flash', area: 'Media', title: 'Change the live camera flash',
      say: ['turn on the flash for the camera', 'turn off the camera flash'],
      cues: ['camera flash'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'Changes the open camera preview’s torch, and reports success only when Android confirms it.',
      gap: 'Verify supported and unsupported lenses on a physical Android phone.',
    ),
    HaleySkill(
      id: 'camera.live_capture', area: 'Media', title: 'Open my camera and take a picture or record video',
      say: ['open my camera and take a picture', 'open my camera and start recording video', 'stop recording video', 'open my camera and turn on the light', 'open my camera and zoom in'],
      cues: ['open my camera and take', 'camera take picture', 'start recording video', 'stop recording video', 'close the camera', 'record video', 'camera turn on light', 'camera zoom in', 'zoom out camera'],
      route: SkillRoute.direct, via: "HaleyLiveCamera: photo and video to the owner's Haley folder, stop and close by voice",
      needs: 'Camera, microphone for video sound', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'file.output_history', area: 'Files', title: 'History of what Haley made',
      say: ['show my output history', 'what did you make today', 'show me the picture from yesterday', 'tell me the names of the sound files you made', 'what songs do I have', 'play the song about trucks', 'play my last song', 'play rain sounds', 'delete the song about trucks', 'rename my last picture to Fox', 'save my last picture', 'share my last picture'],
      cues: ['play the song about', 'play my last', 'play rain sounds', 'delete the song about', 'rename my last', 'save my last', 'share my last', 'call it', 'play number', 'names of', 'how many', 'sound files', 'soundbites', 'songs do i have', 'output history', 'my outputs', 'what did you make', 'things you made', 'picture from yesterday', 'song from yesterday', 'recording from yesterday', 'picture from today', 'made today', 'made yesterday'],
      route: SkillRoute.direct,
      via: 'HaleyOutputHistory: links to what is in the picture and audio catalogs and the Haley library, by kind and day; the Haley screen shows the newest as a row with "See all". Named sounds can use Haley’s own catalog before falling back to the phone player. Removing a link or clearing the history never deletes the output.',
      status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'file.library_delete', area: 'Files', title: 'Delete files Haley made: one, a folder, or older than a time',
      say: ['delete that picture', 'clear out my pictures folder', 'delete everything older than a week', 'delete all my songs older than a month'],
      cues: ['delete that picture', 'delete that song', 'delete that video', 'delete the last picture', 'clear out my', 'clear out this folder', 'clean out my', 'delete everything older than', 'delete everything longer than', 'delete everything in', 'older than a week', 'older than a month'],
      route: SkillRoute.direct,
      via: 'HaleyLibraryVoice: the real files in Haley\'s library (not the history links). Reads back how many files, which folder and the size, waits up to 90 seconds for a spoken yes, then moves them to Haley\'s trash; emptying the trash is its own request with its own yes.',
      confirm: true, status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'file.library', area: 'Files', title: "Haley's library: find, space and cleanup",
      say: ['how much space is Haley using', 'find the picture I made of a sunset', "empty Haley's trash", 'save that song to my library'],
      cues: ['how much space', 'storage overview', 'find the picture i made', 'find my song about', 'clean up haley library', "haley's trash", 'where are my files', 'to my library', 'keep that picture', 'keep that song'],
      route: SkillRoute.direct, via: 'HaleyLibraryVoice: keep the newest made item, readable names and metadata, search, overview; cleanup to trash after yes',
      confirm: true, status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'phone.camera_shot', area: 'Device', title: 'Take a photo or selfie',
      say: ['take a photo', 'take a selfie', 'take a photo in 5 seconds', 'take a picture with the front camera'],
      cues: ['take photo', 'take a photo', 'take selfie', 'take picture with camera'],
      route: SkillRoute.direct, via: "HaleyLiveCamera takes it hands-free, from the card too: front or back camera, with a countdown when asked, saved to the owner's Haley folder. Without Haley's camera in the build, HaleyStandardCommands opens the phone's camera app",
      needs: 'Camera',
    ),
    HaleySkill(
      id: 'phone.screenshot', area: 'Device', title: 'Take a screenshot, then share, read or describe it',
      say: ['take a screenshot', 'screenshot this and send it to Sam', 'take a screenshot and read it to me', 'what is in this screenshot'],
      cues: ['screenshot', 'screen shot', 'screen capture', 'capture screen', 'screen grab', 'take screenshot read it to me', 'what is in this screenshot', 'what on screenshot', 'send screenshot', 'share screenshot'],
      route: SkillRoute.direct,
      via: 'HaleyScreenshot: Screen Control takeScreenshot, kept in the Haley picture library and shown in the picture panel; screen text read at the same moment; share sheet to send. On the wake card (no Haley screen) a plain "take a screenshot" closes the card and asks Android for its own screenshot (Screen Control, Android 9 and up), saved in Screenshots',
      needs: screenControl, status: SkillStatus.partial,
      gap: 'Wake card on Android 14 or newer: ask to read or describe the current app window using local vision, without saving it. Earlier Android screenshots are not guessed. In Haley, screenshot description still uses visible words.',
    ),
    HaleySkill(
      id: 'phone.lock', area: 'Device', title: 'Lock the phone or open the power menu',
      say: ['lock the screen', 'turn off the screen', 'show recent apps', 'open the power menu'],
      cues: ['lock screen', 'lock the screen', 'lock phone', 'turn off screen', 'restart phone', 'power off', 'power menu', 'recent apps', 'quick settings', 'notification shade'],
      route: SkillRoute.direct, via: 'HaleyStandardCommands -> ScreenAutomationService.pressKey (lock, recents, notifications, quick_settings, power_dialog, back); on the wake panel with the shell route on, lock, recents, notifications and quick settings go through the shell',
      needs: screenControl, status: SkillStatus.partial,
      gap: 'Android lets only the owner power off or restart; Haley opens the power menu.',
    ),
    HaleySkill(
      id: 'phone.clipboard', area: 'Device', title: 'Copy, paste and share',
      offer: 'Copy its words', accepts: ['picture:words', 'pdf:words', 'table:words', 'text:words'],
      say: ['copy that', 'copy the selected text', 'paste it here', 'clear the clipboard', 'share this with the notes app'],
      cues: ['copy that', 'selected text', 'paste', 'clipboard', 'share this', 'share with'],
      route: SkillRoute.direct, via: 'HaleyCompanionCommands: copy the last reply or the words selected in the app in front, read or clear the clipboard, paste into the tapped box; share sheet',
      needs: 'Haley Screen Control for pasting into other apps', status: SkillStatus.partial,
      gap: 'A few apps do not show Haley which words are selected; there she says to tap Copy.',
    ),
    HaleySkill(
      id: 'workflow.triggers', area: 'Workflows', title: 'Do something automatically when something happens',
      say: ['when I get home turn on wifi', 'every morning at seven read my schedule', 'when the battery is low tell me'],
      cues: ['when i get', 'every morning', 'every day at', 'when battery', 'whenever', 'automatically when', 'every night'],
      route: SkillRoute.direct, confirm: true, status: SkillStatus.partial,
      via: 'Pipeline Studio trigger steps (see studio.triggers)',
      gap: 'A saved workflow can start by time, unlock, notification, NFC tag, wake word, charging, pocket, dark, walking, named place and Bluetooth, set up by voice (studio.triggers). A named-place Wi-Fi request builds a workflow and trigger together; other combinations still need Studio setup.',
    ),
    HaleySkill(
      id: 'talk.repeat', area: 'Voice', title: 'Say that again',
      say: ['repeat that', 'say that again', 'what did you just say'],
      cues: ['repeat that', 'repeat yourself', 'say again', 'what did you say', 'come again'],
      route: SkillRoute.direct, via: 'HaleyStandardCommands (repeats the last reply)',
    ),
    HaleySkill(
      id: 'talk.help', area: 'Voice', title: 'What can you do',
      say: ['what can you do', 'what commands do you know', 'what can I do here', 'what are my options', 'help me with this screen'],
      cues: ['what can you do', 'what commands', 'what can i say', 'what can i ask', 'what are you able'],
      screenCues: ['what commands', 'what options', 'what choices', 'what buttons', 'what controls', 'what actions', 'what available', 'what possible', 'what works', 'what do', 'what use', 'what tap', 'what done', 'what ask', 'what say', 'what press', 'what choose', 'what click', 'what tapped', 'what pressed', 'what clicked', 'what pick', 'what tell', 'what give', 'how work', 'how use', 'how navigate', 'how control', 'help me', 'help with', 'show options', 'list commands', 'help on', 'help navigate', 'show controls', 'show commands', 'available actions', 'available commands', 'which actions', 'which buttons', 'which commands', 'which options', 'walk through'],
      route: SkillRoute.direct, via: 'HaleyStandardCommands help (built from this skill book)',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'plan.math', area: 'Planning', title: 'Quick maths, units, dates, spelling, coin and dice',
      say: ['what is 15 percent of 80', 'convert 5 miles to kilometers', 'how many days until Christmas', 'flip a coin', 'how do you spell necessary'],
      cues: ['percent of', 'plus', 'minus', 'times', 'divided by', 'multiplied by', 'convert to', 'how many days until', 'flip coin', 'toss coin', 'roll dice', 'roll die', 'how spell'],
      route: SkillRoute.direct, via: 'HaleyStandardCommands (offline, no model)',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'plan.world_clock', area: 'Planning', title: 'The time in another city or country',
      say: ['what time is it in Beijing', 'time in London', "what's the time in Tokyo"],
      cues: ['time in', 'what time is it in'],
      route: SkillRoute.direct, via: 'HaleyDeviceFacts -> HaleyWorldClock (phone clock and zone table, offline; app, wake panel and headless engine)',
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'app.theme', area: 'Device', title: "The phone's dark or light mode, or Haley's own",
      say: ['turn off dark theme', 'switch to dark mode', 'use light theme', 'turn on your dark mode'],
      cues: ['dark mode', 'light mode', 'dark theme', 'light theme'],
      route: SkillRoute.direct, via: "HaleyStandardCommands -> the phone's dark theme by her fast route; her own look (SettingsService.setThemeMode) when asked for or without a shell",
      status: SkillStatus.ready,
    ),
    HaleySkill(
      id: 'talk.dictionary', area: 'Voice', title: 'Define a word, synonyms and opposites',
      say: ['define serendipity', 'what does ubiquitous mean', 'another word for happy', 'opposite of generous'],
      cues: ['define', 'definition of', 'meaning of', 'what mean', 'synonym', 'synonyms', 'another word', 'thesaurus', 'opposite of', 'antonym'],
      route: SkillRoute.direct, via: 'HaleyDictionary (Open English WordNet file, binary search on disk, no model)',
      status: SkillStatus.partial,
      gap: 'Needs the Open English WordNet file (CC BY 4.0, about 10 MB) converted into files/models/dictionary; download waits for the owner.',
    ),
    HaleySkill(
      id: 'media.phone_sound', area: 'Media', title: 'Use a sound I made as ringtone, alarm or notification',
      say: ['set my ringtone to Rain', 'set that sound as my ringtone', 'use it as my alarm sound', 'make that my notification sound'],
      cues: ['ringtone', 'as my ringtone', 'alarm sound', 'notification sound', 'as my alarm'],
      route: SkillRoute.direct,
      via: 'Generated audio screen -> Use as ringtone (HaleyPhoneSounds -> generated_audio prepareSound/confirmSound)',
      needs: 'Owner switch "Ringtone and alarm sounds" and Modify system settings', confirm: true,
      status: SkillStatus.partial,
      gap: 'Spoken selection requires the final on-screen review.',
    ),
    HaleySkill(
      id: 'studio.record', area: 'Studio', title: 'Record audio',
      say: ['start recording', 'record a voice memo'],
      cues: ['start recording', 'record voice memo', 'record memo', 'begin recording', 'new recording', 'record audio'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): record (AAC, private studio folder)',
      needs: 'Microphone',
    ),
    HaleySkill(
      id: 'studio.notes', area: 'Studio', title: 'Transcribe a recording and find decisions or to-dos',
      say: ['transcribe my last recording', 'summarize the meeting', 'turn the recording into notes', 'what were the action items from the meeting', 'what did we decide in the meeting', 'record the meeting'],
      cues: ['transcribe', 'transcript', 'summarize recording', 'summarize meeting', 'recording into notes', 'notes from recording', 'notes from meeting', 'action items', 'decide in meeting', 'decisions from recording', 'record meeting', 'record lecture'],
      route: SkillRoute.direct,
      via: 'HaleyRecordingNotes: local speech and summary; sourced decision quotes and to-dos kept beside the recording; to-dos only added on yes',
      needs: 'Microphone; the offline voice bundle', status: SkillStatus.needsDeviceTest,
    ),
    HaleySkill(
      id: 'studio.stop_recording', area: 'Studio', title: 'Stop recording and save it',
      say: ['stop recording'],
      cues: ['stop recording', 'end recording', 'finish recording'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): record stop, saved as Recording N',
    ),
    HaleySkill(
      id: 'studio.list', area: 'Studio', title: 'Show my recordings and the studio',
      say: ['show my recordings', 'open the audio studio'],
      cues: ['my recordings', 'recordings', 'audio studio', 'video studio', 'open audio studio', 'voice memos'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): list',
    ),
    HaleySkill(
      id: 'studio.delete', area: 'Studio', title: 'Delete a recording (to the studio trash) or bring it back',
      say: ['delete that last recording', 'undo delete'],
      cues: ['delete last recording', 'delete recording', 'delete that recording', 'undo delete', 'bring back recording'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): moves to .trash, undo restores',
    ),
    HaleySkill(
      id: 'studio.load', area: 'Studio', title: 'Find a song or video on the phone and load it into the studio',
      say: ['find and load This Must Be Love by Phil Collins into our audio studio', 'load my holiday video into the studio'],
      cues: ['load into studio', 'load in studio', 'find load studio', 'put into studio', 'open in studio'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): MediaStore search (title, artist, album, file name, close spellings), asks which when several, copies into the studio',
      needs: 'Music and videos (READ_MEDIA_AUDIO / READ_MEDIA_VIDEO) or all-files',
    ),
    HaleySkill(
      id: 'studio.play', area: 'Studio', title: 'Play, pause and move through a studio item',
      offer: 'Play it', accepts: ['audio', 'video'],
      say: ['play the last recording', 'go to 1:30', 'skip ahead 10 seconds'],
      cues: ['play last recording', 'play recording', 'go to', 'play it back', 'skip ahead seconds'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): media_kit player',
    ),
    HaleySkill(
      id: 'studio.video', area: 'Studio', title: 'Play a video in the studio',
      say: ['play the video of the beach'],
      cues: ['play video', 'watch video', 'video of'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): load + play (media_kit video)',
      needs: 'Music and videos',
    ),
    HaleySkill(
      id: 'studio.trim', area: 'Studio', title: 'Trim to a part',
      say: ['trim it to the first 30 seconds', 'keep from 0:10 to 0:40', 'keep only the part between 1.5 and 4 seconds'],
      cues: ['trim', 'keep first', 'keep last', 'keep from', 'keep only the part between'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): FFmpeg trim, new file',
    ),
    HaleySkill(
      id: 'studio.cut', area: 'Studio', title: 'Cut a part out',
      say: ['cut out 1:00 to 1:20', 'remove the first 5 seconds'],
      cues: ['cut out', 'remove first', 'remove last', 'cut from', 'cut first', 'cut last'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): FFmpeg aselect/select, new file',
    ),
    HaleySkill(
      id: 'studio.fade', area: 'Studio', title: 'Fade in or out',
      say: ['fade out over 5 seconds', 'add a fade in'],
      cues: ['fade in', 'fade out'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): FFmpeg afade/fade, new file',
    ),
    HaleySkill(
      id: 'studio.normalize', area: 'Studio', title: 'Even out, raise or lower the volume',
      say: ['normalize it', 'make it louder'],
      cues: ['normalize', 'normalise', 'even out volume', 'make louder', 'make quieter'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): FFmpeg loudnorm / volume, new file',
    ),
    HaleySkill(
      id: 'studio.edit_last', area: 'Studio', title: 'Edit a generated sound or song',
      say: ['edit the latest generated audio', 'edit the latest song', 'edit my last sound', 'edit the second sound'],
      cues: ['edit last sound', 'edit latest song', 'edit generated audio', 'edit latest generated audio', 'edit my last sound', 'edit the second sound'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio: open an exact audio version in the editor (nth from the generated list); an edit naming a made sound with nothing open asks to open it first, never guesses',
    ),
    HaleySkill(
      id: 'studio.gain', area: 'Studio', title: 'Set gain in decibels',
      say: ['set gain to 3 decibels', 'adjust gain by -6 dB'],
      cues: ['set gain', 'adjust gain', 'change gain'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio: saves a gain-adjusted copy',
    ),
    HaleySkill(
      id: 'studio.loop', area: 'Studio', title: 'Audition an audio range in a loop',
      say: ['loop from 1.5 seconds to 4 seconds', 'stop looping'],
      cues: ['loop from', 'loop it from', 'stop looping'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio playback only; does not change the file',
    ),
    HaleySkill(
      id: 'studio.undo_redo', area: 'Studio', title: 'Go between original and edited audio',
      say: ['undo the last edit', 'redo the last edit'],
      cues: ['undo last edit', 'redo last edit'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio keeps both copies',
    ),
    HaleySkill(
      id: 'studio.cancel_edit', area: 'Studio', title: 'Cancel an unpublished audio edit',
      say: ['cancel audio edit', 'stop the audio export'],
      cues: ['cancel audio edit', 'stop audio export'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio cancels only the active editor export',
    ),
    HaleySkill(
      id: 'studio.convert', area: 'Studio', title: 'Convert to another format',
      say: ['convert it to mp3', 'save it as wav'],
      cues: ['convert to mp3', 'to mp3', 'to wav', 'to flac', 'to m4a', 'to ogg', 'to mp4', 'save as mp3', 'save as wav'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): FFmpeg re-encode by extension, new file',
    ),
    HaleySkill(
      id: 'studio.join', area: 'Studio', title: 'Join recordings',
      say: ['join the last two recordings', 'combine recordings 1 and 2'],
      cues: ['join recordings', 'combine recordings', 'merge recordings', 'join last two'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): FFmpeg concat, new file',
    ),
    HaleySkill(
      id: 'studio.extract_audio', area: 'Studio', title: 'Take the sound out of a video',
      say: ['extract the audio from this video'],
      cues: ['extract audio', 'audio from video', 'sound from video', 'soundtrack from'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): FFmpeg -vn, new file',
    ),
    HaleySkill(
      id: 'studio.speed', area: 'Studio', title: 'Speed up, slow down or reverse',
      say: ['speed it up', 'play it at half speed', 'reverse it'],
      cues: ['speed it up', 'slow it down', 'half speed', 'double speed', 'reverse it', 'backwards'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): FFmpeg atempo/setpts/areverse, new file',
    ),
    HaleySkill(
      id: 'studio.rename', area: 'Studio', title: 'Rename a studio item',
      say: ['rename it to Morning idea'],
      cues: ['rename it', 'rename recording', 'call it'],
      route: SkillRoute.direct, via: 'HaleyMediaStudio (studio panel over any screen): rename (title only)',
    ),
    HaleySkill(
      id: 'phone.install_app', area: 'Device', title: 'Install an app file',
      say: ['install this apk', 'install the app file I picked'],
      cues: ['install this apk', 'install apk', 'install the app file', 'install app file'],
      route: SkillRoute.direct, confirm: true,
      via: 'HaleyAppInstall: the .apk picked on the Files page or named in Downloads; one clear yes naming the app, its version and where the file is; then pm install through her shell where it is connected, else Android\'s own installer, which needs "Install unknown apps" for Haley (she opens that setting). Never while locked, never a file nobody asked about. An install cannot be undone.',
    ),
    HaleySkill(
      id: 'phone.redmagic', area: 'Device', title: 'RedMagic fan and performance mode',
      say: ['turn the fan on', 'turn on performance mode'],
      cues: ['turn the fan', 'fan on', 'fan off', 'fan speed', 'performance mode', 'performance profile'],
      route: SkillRoute.direct,
      via: 'HaleyRedMagicRoute, on a RedMagic (nubia) phone only: a value this phone has shown her (HaleyLearnedSettings) is set directly; otherwise she opens the maker\'s game panel, where both are, and says so.',
      gap: 'Setting them directly needs the value learned on the RedMagic first; until then she opens the panel.',
    ),
    HaleySkill(
      id: 'pc.file_drop', area: 'Device', title: 'Send a file from my computer',
      say: ['send a file from my computer', 'start the file drop', 'stop the file drop', 'what came from my computer', 'open the last file from my computer'],
      cues: ['file from my computer', 'came from my computer', 'file drop', 'files from my pc', 'stop receiving files'],
      route: SkillRoute.direct,
      via: 'HaleyFileDrop: a small page on the home Wi-Fi that any browser on the computer opens, with the code she gives. Off until a yes. Files are filed by kind like everything else (HaleyFiling). Stops ten minutes after the last file, after five wrong codes, by voice, from the notice and on the Files page. The computer and the phone both show each file as it comes, with Cancel, where it was filed or why it did not arrive; the Files page keeps a list.',
    ),
    HaleySkill(
      id: 'pc.link', area: 'Device', title: 'Sync with my PC',
      say: ['sync with my PC', 'pair with my PC', 'sync on any Wi-Fi', 'when did you last sync', 'unpair my PC'],
      cues: ['sync with my pc', 'sync with my computer', 'pair with my pc', 'sync on', 'last sync', 'unpair my pc'],
      route: SkillRoute.direct, status: SkillStatus.needsDeviceTest,
      via: 'PC sync settings and paired encrypted data exchange over Iroh',
    ),
  ];

  /// Spoken examples for the December 13–15 changes. Each is a real
  /// skill-book phrase and points back to that entry's cue and existing route.
  static const recentHelp = <(String, String, String)>[
    ('talk.help', 'Screen options', 'what can I do here'),
    ('media.screen_look', 'Describe the screen', 'what is on my screen'),
    ('screen.circle', 'Pick a region of the screen', 'circle to search'),
    ('camera.live_capture', 'Camera light', 'open my camera and turn on the light'),
    ('phone.clipboard', 'Copy selected words', 'copy the selected text'),
    ('phone.clipboard', 'Paste into the current field', 'paste it here'),
    ('phone.home_close', 'Close a phone app', 'close Chrome'),
    ('phone.dictate', 'Dictate into the current app', 'start dictating'),
    ('talk.translate', 'Interpret a conversation', 'start interpreter mode in English and Spanish'),
    ('talk.voice', 'Choose an installed voice', 'use a deeper voice'),
    ('phone.scroll', 'Advance a presentation', 'next slide'),
    ('slides.edit', 'Add a presentation slide to a copy', 'add a slide about sales'),
    ('online.read_page', 'Read a whole web page', 'read this web page to me'),
    ('online.download', 'Download a copied link', 'download the link I copied'),
    ('pc.file_drop', 'Receive a file from the PC', 'send a file from my computer'),
    ('files.export', 'Export copies into Files', 'export everything'),
    ('models.selection', 'Check offline model speed', 'how many tokens per second'),
    ('models.selection', 'Set the offline context', 'set context to 2048'),
    ('app.own_setting', 'Find a setting without changing it', 'find setting automatic listening time'),
    ('app.own_setting', 'Find the voice identity switch', 'find setting know my voice'),
    ('code.run', 'Run code after approval', 'run this code'),
    ('studio.triggers', 'Schedule a saved workflow', 'run my morning workflow at 8 every day'),
    ('file.output_history', 'Play a sound from the library when available', 'play rain sounds'),
    ('phone.media_in_app', 'Ask the phone music player for jazz', 'play some jazz'),
    ('phone.media_in_app', 'Ask for your liked playlist', 'play my liked songs'),
    ('media.phone_sound', 'Review a ringtone', 'set my ringtone to Rain'),
    ('online.mail_account', 'Stay in one mail account', 'check my gmail'),
    ('online.telegram', 'Open Telegram setup', 'pair Telegram'),
    ('memory.starter_files', 'Open starter files', 'show my starter files'),
    ('media.sound', 'Make a sound', 'make the sound of rain'),
    ('media.music', 'Make music when its model or service is ready', 'make thirty seconds of calm piano music'),
    ('phone.sensor_record', 'Chart recorded sensor data', 'show my light levels today'),
    ('online.place_hours', 'Check a nearby store when online', 'is my nearest Walmart open'),
    ('phone.redmagic', 'On a supported RedMagic, ask for the fan', 'turn the fan on'),
    ('phone.install_app', 'Review installing an app file you picked', 'install this apk'),
    ('backup.make', 'Open private backup review', 'back up my haley'),
    ('app.open_page', 'Find Android permissions', 'show me the permissions page'),
  ];

  /// These copy commands appear in spoken help only when their direct owner
  /// handler is in the build. This keeps help honest across partial merges.
  static const recentCopyHelp = <(String, String, String)>[
    ('slides.edit', 'Add a bullet to a copy', 'add a bullet to slide 2 saying Results'),
    ('slides.edit', 'Make slide text larger in a copy', "make slide 3's text bigger"),
    ('doc.edit_text', 'Add a paragraph to a report copy', 'add a paragraph about costs to my report'),
    ('doc.edit_text', 'Fix spelling in a report copy', 'fix the spelling in my report'),
  ];

  static final _word = RegExp(r"[a-z0-9][a-z0-9'-]*");

  static Set<String> _words(String text) =>
      _word.allMatches(text.toLowerCase().replaceAll("'", '')).map((m) => m.group(0)!).toSet();

  static final _help = all.firstWhere((s) => s.id == 'talk.help');
  static final _context = _words('here screen app page site website window menu');
  static final _question = _words("hey ok okay haley please now so and what whats whatre is are all kind of sort voice command commands things thing options buttons controls actions choices stuff can could should would may will do i you we use say ask tap press click choose pick tell give me to have for on in with from at this that the my your current available possible work works there how navigate control help show teach done be tapped pressed clicked right else list which walk through please currently about around right guide");

  // Scope the existing help skill before open-ended planning. Unknown subjects
  // (e.g. "what can I do here in Boston") belong to the ordinary router.
  static bool screenQuestion(String request) {
    final w = _words(request.replaceAll('’', "'"));
    if (w.contains('whats') || w.contains('whatre')) w.add('what');
    if (w.contains('do') && w.contains('what') && !w.any(const {'can','could','should','would','may','options','choices','buttons','commands','actions','controls'}.contains)) return false;
    if (!w.any(_context.contains) && !w.contains('options') && !w.contains('choices')) return false;
    if (!w.every((word) => _context.contains(word) || _question.contains(word))) return false;
    return _cueScore(_help.screenCues, w) > 0;
  }

  /// Score of the best cue group fully contained in [words]; longer groups win.
  // Do not tag a qualified home light as a phone setting by token overlap.
  static int _score(HaleySkill skill, Set<String> words) =>
      const {'phone.night_light', 'doc.choose_resume', 'sensor.spirit_level', 'camera.live_flash'}.contains(skill.id)
          ? 0
          : _cueScore(skill.cues, words);

  static int _cueScore(List<String> cues, Set<String> words) {
    var best = 0;
    for (final cue in cues) {
      final parts = _words(cue);
      if (parts.isNotEmpty && words.containsAll(parts)) {
        final score = parts.length * 10 + parts.fold<int>(0, (n, w) => n + w.length);
        if (score > best) best = score;
      }
    }
    return best;
  }

  /// The skill that fits what the owner said, or null when none clearly does.
  static HaleySkill? match(String request) {
    if (screenQuestion(request)) return _help;
    if (isVisibleScreenSummaryRequest(request)) {
      return all.firstWhere((skill) => skill.id == 'media.screen_look');
    }
    if (parseHaleyMediaSleep(request) != null) {
      return all.firstWhere((skill) => skill.id == 'phone.media_sleep_timer');
    }
    if (cameraFlashState(request) != null) return all.firstWhere((s) => s.id == 'camera.live_flash');
    if (wantsSpiritLevel(request)) return all.firstWhere((s) => s.id == 'sensor.spirit_level');
    if (wantsWebsiteContactForm(request)) {
      return all.firstWhere((skill) => skill.id == 'code.web_edit');
    }
    if (wantsResumeDocument(request)) {
      return all.firstWhere((skill) => skill.id == 'doc.choose_resume');
    }
    if (HaleyPhoneNightLight.parse(request) != null) {
      return all.firstWhere((skill) => skill.id == 'phone.night_light');
    }
    final words = _words(request);
    if (words.isEmpty) return null;
    HaleySkill? best;
    var bestScore = 0;
    for (final skill in all) {
      final score = _score(skill, words);
      if (score > bestScore) {
        bestScore = score;
        best = skill;
      }
    }
    return best;
  }

  /// The skill named by a word or two of one of its cues ("translate" for "translate to").
  static HaleySkill? about(String words) {
    final said = _words(words);
    if (said.isEmpty || !said.any((w) => w.length > 3)) return null;
    for (final skill in all) {
      if (skill.cues.any((cue) => _words(cue).containsAll(said))) return skill;
    }
    return null;
  }

  /// Where a voice request goes when no fast route took it, so a built skill is never
  /// answered by the chat model: the Jarvis intent its route names, or the planner for a
  /// built tool or screen skill. Null for chat, talk skills, unbuilt skills, weak matches
  /// and direct skills that only their own phrasings reach.
  static ({String? intent, bool planner, HaleySkill skill})? voiceRoute(String request) {
    final words = _words(request);
    if (words.isEmpty) return null;
    HaleySkill? best;
    var bestScore = 0;
    for (final skill in all) {
      final score = _score(skill, words);
      if (score > bestScore) {
        bestScore = score;
        best = skill;
      }
    }
    if (best == null || bestScore < 15 || best.status == SkillStatus.notBuilt || best.id.startsWith('talk.')) return null;
    final intent = RegExp(r'Jarvis ([a-z][A-Za-z]+)(?: / [a-zA-Z]+)* intents?').firstMatch(best.via)?.group(1);
    if (intent != null) return (intent: intent, planner: false, skill: best);
    if (best.route != SkillRoute.direct) return (intent: null, planner: true, skill: best);
    return null;
  }

  /// One compact line for the offline planner, or null when the matching skill is not a
  /// goal-loop skill that is built. Kept under [maxHint] so the trusted prompt stays in budget.
  static const maxHint = 240;
  static String? hintFor(String goal, {bool screenControl = false}) {
    final skill = match(goal);
    if (skill == null || skill.recipe.isEmpty || skill.status == SkillStatus.notBuilt) return null;
    if (skill.route == SkillRoute.direct) return null;
    if (skill.route == SkillRoute.screen && !screenControl) return null;
    return 'SKILL ${skill.title}: ${skill.recipe}';
  }

  /// What to tell the owner when they ask for something that is not built yet.
  static String? notBuiltReply(String request) {
    final skill = match(request);
    if (skill == null || skill.status != SkillStatus.notBuilt) return null;
    return "I can't do that yet: ${skill.title.toLowerCase()} isn't built into this version.";
  }

  /// The sweep as a Markdown table (tool/print_skill_book.dart).
  static String toMarkdown() {
    String status(SkillStatus s) => switch (s) {
          SkillStatus.ready => 'Ready',
          SkillStatus.needsDeviceTest => 'Needs phone test',
          SkillStatus.partial => 'Partial',
          SkillStatus.notBuilt => 'Not built',
        };
    final b = StringBuffer('| Area | Skill | Say | How | Needs | Offline | Status | Gap |\n|---|---|---|---|---|---|---|---|\n');
    for (final s in all) {
      final how = switch (s.route) {
        SkillRoute.tool => s.actions.isEmpty ? 'goal loop' : 'goal loop: ${s.actions.join(' → ')}',
        SkillRoute.screen => 'screen control: ${s.actions.join(', ')}',
        SkillRoute.direct => s.via.isEmpty ? 'direct' : s.via,
      };
      b.writeln('| ${s.area} | ${s.title}${s.confirm ? ' (asks first)' : ''} | "${s.say.first}" | $how | '
          '${s.needs.isEmpty ? '-' : s.needs} | ${s.offline ? 'yes' : 'no'} | ${status(s.status)} | ${s.gap} |');
    }
    return b.toString();
  }
}
