# Aide (pocket-aide)

Aide is one chat box on the iPhone. You type what you want and Friday's own rules, with Apple's
on-device model through the Foundation Models framework, work it out on the phone. What leaves the
phone is the words of a question you ask the web (see *Quick web answers* below), once you set it
up the passphrase-encrypted backup in your own iCloud Drive (see *Encrypted backup to iCloud Drive*
below), and - only if you turn it on - the masked words of a request Friday's rules don't
understand, sent to a free online model for understanding (see *Online understanding* below).

## What it does today

The app shows as **Friday** on the Home Screen (the bundle id is unchanged, so a new build installs
over the old one).

- **Speak instead of typing.** Tap the mic in the message box and say what you want in English. The
  mic **only types**: your words go into the box where the cursor is, after anything already there,
  which is never erased - stop to think and the words before the pause stay, and each spoken line
  goes in once, however the recognizer reports and revises it. While it listens the
  box shows the words as they come and takes no typing, so nothing you type is lost. Tap the mic again, or
  stop talking for about 2 seconds, and listening stops with the words left in the box to read and
  correct. **Nothing is sent until you tap send.** Speech is turned into text on the iPhone itself, in the phone's own
  English (en-IN, en-CA, ...) or US English; if the phone cannot do that on the device, Friday says
  so and does not listen. iOS asks for the microphone and speech recognition the first time.
- **Spoken replies.** Short replies are read aloud. A list is shown, and only its count is read
  ("You have 3 reminders today"). A reply about one reminder is read title first with a short
  time - *"buy medicine, today at 2:27 AM"* - never the year, a timestamp or a time zone; the
  screen keeps the full date. The speaker button at the top turns this on or off; the
  Ring/Silent switch silences it. Speaking stops when you tap the mic or start typing.
- **The voice.** Friday reads replies with the best English voice on the iPhone, a female voice
  first: a Premium female voice, then an Enhanced female voice, then any Premium or Enhanced voice,
  and only then the small standard voice the phone ships with. A voice in the English the phone
  listens in (en-IN, en-US, ...) comes first. It speaks at the system's natural rate and pitch. To
  pick another voice, tap **...** at the top right, then **Voice**: the installed English voices are
  listed by quality, each with a play button to hear a sample, and **Automatic** goes back to the
  best one. The choice is remembered. See [Getting a natural voice](#getting-a-natural-voice).
- **The look.** The message box starts in the middle of the screen and moves to the bottom after
  the first message. The button at the top left switches between Light, Dark and System.
- **Reminders.** Type something like *"remind me to pay the hydro bill Friday at 6pm"*. Aide
  creates the reminder in your default Reminders list and replies with the date and time spelled
  out. Relative dates ("Friday", "tomorrow morning", "in 2 hours") are worked out in the phone's own
  time zone. A day given with no time is set for 9:00 AM (for today after 9, it is set for the day
  with no time). If the date has already passed, Aide asks you again instead of creating it.
  Right after one is created, *"change its time to 9 AM"* changes that reminder, keeping its date.
- **Reading reminders back.** Ask *"show me today's reminders"*, *"what's due tomorrow"*,
  *"anything overdue?"*, *"reminders for the next 3 days"* or *"all my reminders"*. Aide reads every
  Reminders list and shows each reminder with its due time, sorted by time, with a count. "Today"
  includes ones already past due today; older overdue ones are counted in one extra line. The list
  is built straight from what Reminders returned, not written by the model. If Aide cannot read
  Reminders, it says so and how to allow it - it never says you have none.
- **Deleting and moving a reminder.** Say *"delete the buy groceries one"* or *"move the 1pm one
  to tomorrow at the same time"*. Aide looks first in the list it last showed, then in the next 30
  days. If more than one reminder fits it asks which; if none does it says so. Nothing changes until
  you tap **Yes** under its question, which shows the reminder and, for a move, the new due time.
  **Cancel** changes nothing.
- **Follow-ups.** You don't have to repeat what you're talking about. After a list, *"what about
  tomorrow?"* or *"and Friday?"* lists that day, and *"delete the second one"* or *"the 1pm one"*
  means one from the list shown. After creating a reminder, or once one reminder has been picked
  out, *"move it to 5pm"* or *"delete it"* means that one. Right after reminders are shown,
  *"can you delete this?"*, *"want to delete it?"* or *"move it to 5pm"* is worked out on the phone
  and the **Yes** / **Cancel** question comes at once; if several were shown, Friday asks which,
  with a button for each. Deletes and moves still wait for **Yes**.
  Friday keeps a short summary of the conversation in the app (the topic, the reminders last shown
  and the last few messages) and gives it to the model with every message, so it fits the
  on-device model's small memory. Say *"new topic"* or *"start over"*, or tap the pencil button at
  the top right, to start a new conversation; after 3 hours without a message, it starts a new one
  by itself.
- **Notes - save a fact, ask about it later.** Say or type *"note: paid gas bill 1250 on the 3rd"*,
  *"note bought engine oil"* or *"remember that the plumber is Ravi"*. Friday keeps your words exactly
  as you gave them, with the day they are about: the day your words name, read backwards (*"on the
  3rd"* is the most recent 3rd, *"last Tuesday"* the Tuesday just gone, *"last month"* the whole of
  last month, *"3 days ago"*, *"yesterday"*, *"in November"*), or else the day you saved it. A date
  still to come or one that does not exist (*"tomorrow"*, *"31 June"*) is not used, and the reply
  says so. Then ask *"when did I last buy oil?"* - Friday answers with the most recent matching
  note's date and quotes it, with any earlier ones under it - or *"what was the electricity
  consumption last month?"*, answered from the notes in that month. Every date and amount in an
  answer is copied from the saved note and checked in code; if no note matches, Friday says so and
  does not guess. *"When was that?"* after an answer gives that note's date again. Each note shown
  has a **Share** button that opens the share sheet, so you can send it to Apple Notes (Friday never
  opens the Notes app itself). A note just saved has **Undo**; *"delete the gas bill note"* asks
  first and deletes only on **Yes**. Notes live only on the iPhone, in Friday's own storage.
- **Notes from a screenshot, with a reminder.** Tap the photo button left of the message box, or
  long-press in the box and tap **Paste** to paste a screenshot (text paste works as before). The
  picture waits in the box as a thumbnail with an **x** to take it out - several can wait - and
  nothing is sent until you tap **send**, together with your words. Say *"save it and remind me 3
  days before expiry"*:
  - Friday reads the text in the picture **on the iPhone** (Apple's Vision text recognition; nothing
    leaves the phone), and code finds a coupon or promo code (*UBER50*), an amount (*50% off*,
    *₹150*) and the dates - expiry, valid till, due (*"Expires 31 Dec"*, *"valid till 31/12/2026"*).
    A date with no year is the next one still to come. If the date is not in the picture, say it
    (*"... it expires on Dec 31"*).
  - It saves **one note**: the picture (kept in Friday's own storage), a short description (*Uber
    coupon*), the code, the date and your words - and, when you ask, **a reminder** linked to it:
    the expiry minus the days you said, at **9 am** unless you name a time (*"a week before at 6
    pm"*). The reminder's notes say which note it belongs to. If no date is found anywhere, Friday
    asks one short question (*"When does it expire?"*) and sets the reminder from your answer.
  - **Every code, amount and date in a reply is copied from the text read from the picture or from
    your words**, and checked in code before it is shown; the on-device model only helps say what
    kind of item it is (coupon, bill, ticket...) when the words do not.
  - *"My Uber coupon"* or *"coupons expiring this month"* brings it back with its picture (tap it to
    see it full size), the code with a **Copy** button, and the reminder. *"Delete my Uber coupon"*
    asks **Yes** or **Cancel**, and after **Yes** offers to delete the linked reminder too, with its
    own **Yes**. **Undo** under a note just saved removes the note, its picture and its reminder.
  - Reading each picture's text has the same 15-second limit as other waits (and the whole send
    stays under the chat's 2-minute limit); if it runs out, the picture is saved with your words
    and the reply says what was not read.
  - Words that name an album (*"save it to Receipts"*) save the picture to that album as before.
    Pictures sent with no words get one question: a note, or an album?
  - **A picture of a card or ID.** When the text read holds a card number (one that passes the
    Luhn check), an Aadhaar, PAN or passport number, or a bank account number, the note keeps it
    masked to its last 4 (*•••• 1111*), and the picture and its text stay out of the notes copy.
    A number shaped like one that fails its check - one digit misread - is masked the same way.
    The kind is read as Documents reads it, so it is filed there as the kind it was offered as.
    Friday asks once: *"This looks like a card - save it in Documents instead?"* **Yes** saves the
    picture in Documents with the full number behind Face ID and deletes the note; **Cancel** keeps
    the note as it is.
- **A weekly copy of your notes.** Once a week, when Friday comes to the front, every note is copied
  into a plain text file (*Friday notes 2026-12-14.txt*) in **Files > On My iPhone > Friday**, so
  nothing is lost if a 7-day refresh is missed. Pictures kept with notes are copied beside it, into
  a **Friday note pictures** folder, and each such note lists its picture, code, date and reminder.
  A picture that shows a card or ID number, and the text read from it, are left out of the copy.
  Say *"export my notes"*, or use **Copy notes to Files now** in the **...** menu at the top right,
  for a copy at once; **Choose folder for notes copy** in the same menu picks another folder once.
- **News.** Say *"news"*, *"what's the news"* or *"news about cricket"* (also *"cricket news"*).
  Friday shows 5 to 8 current stories, each with the publisher's own headline exactly as published,
  the source, how old it is (*2h*), and up to two lines of the feed's own description. Tap a story to
  read it in Safari. Spoken replies say only *"Here are 6 stories"*; the list is shown. The phone
  fetches each feed (RSS or Atom) straight from the publisher, with no account, key or server in
  between, and keeps it for 15 minutes so asking again is instant. If a source can't be read, the
  reply names it. With a topic, only stories whose headline or description mention it are shown;
  when your sources have fewer than three, Friday also searches Google News for it in your region.
  - **Which stories.** The on-device model only picks the most important stories, orders them and
    drops ones that report the same event twice; it sees numbered headlines and answers with
    numbers, so it never rewrites a headline. Repeats are also removed in code. If the model is
    unavailable, or takes longer than 8 seconds, the newest stories are shown in time order. A news
    request worded so the quick commands don't recognise it (*"anything in the news about the
    floods?"*) goes to the model, which fetches the news itself; the model is busy with that
    message then, so those stories are also shown newest first.
  - **Sources.** News starts from **Google News top stories** for your iPhone's own language and
    region (*Settings > General > Language & Region*). *"Add news from BBC"* adds a source,
    *"remove Google News"* removes one, *"news sources"* lists them. The list is kept on the phone;
    the last source stays, so there is always somewhere to look. Friday knows the feeds of BBC News,
    The Guardian, NPR, Al Jazeera, The Hindu and NDTV by name; for any other name it asks for the
    website (for example *"samplenews.com"*) and finds the feed from the feed link the site
    publishes in its own page.
- **Quick commands.** *"Remind me to X at 6pm"* (also *tomorrow*, *tonight*, *on Friday*),
  *"note: ..."*, *"show today's reminders"*, *"when did I last ..."*, *"export my notes"*, the
  news commands above and the contact and message requests below are
  read by the app's own code first, which is far quicker than the on-device model; anything the code
  cannot read completely goes to the model as before. These also work while Apple Intelligence is
  unavailable.
- **Self-test.** **...** > **Self-test** at the top right checks this build on the phone: whether
  the on-device model is available and its context size, a timed sample reminder read both by code
  and by the model (and the time the quick path saves), a sample note saved, asked about and deleted
  (never touching your own notes), when the 7-day signature runs out, and the last notes copy. It
  exists because the model cannot run in the GitHub build.
  **Run conversation check** on the same screen replays the conversation scenarios whose turns need
  the model (see "Conversation scenarios" below) through this phone's own on-device model, against
  test data only, and shows the pass rate and the ids that failed - screenshot it to report back.
- **Reminders read in code.** *"Add a reminder to send salary slip on 30th each month"*, *"remind me
  to buy medicine after 5 mins"*, *"tmrw 7am gym"*, *"remind me next fri to renew car insurance"*,
  *"daily 8 pm remind me to take BP tablet"* are read by code: the date, the time and the repeat
  (every day, every weekday, every week on a day, every month on a date, every year) are said back,
  and a time that was not given is 9:00 AM and said so. When something is missing (*"Add a reminder
  to send salary"*) Friday asks one question and keeps the draft, so *"Each month"* and then
  *"30th"* finish it. *"no, make it 4:30"*, *"later, 30 min"*, *"prepone dentist by 1 hour"*,
  *"rename it to call HDFC"*, *"delete all reminders"* and *"done"* each give a Yes / Cancel card. A
  typed or spoken *"yes"* or *"no"* answers the card on screen, as its buttons would.
- **Refresh reminder.** From day 5 after installing or refreshing in AltStore, a thin line at the top
  says how many days are left before Friday needs a refresh.
- **Medicines.** Say *"medicines"*, *"medicine list"* or *"refill"* and Friday lists your
  medicines with the days each has left, soonest to run out first. Tap one (or name it) to see its
  quantity, daily dosage and days left, with three buttons:
  - **Refill** asks how many tablets you are adding and **adds** them to what is left.
  - **Update quantity** asks for the actual total you have and **replaces** the stock with it (for
    when some expired, or the medicine changed).
  - **Change dosage** asks for the tablets at morning, afternoon, lunch and dinner, one at a time
    (0 for none, 0.5 for half), and leaves the stock alone.

  After opening one, *"refill it with 30"* or *"update quantity to 50"* means that one. Say
  *"add a medicine"* (or *"add Metformin, 60 tablets, 1 morning 1 dinner"*) to add one, and
  *"remove Metformin"* to remove one - nothing is removed until you tap **Yes**. Every reply about
  medicines is built from what is stored on the phone, not written by the model. The medicines are
  kept only on this iPhone, in Friday's own storage.
- **Running low.** Ten days before a medicine runs out, Friday sends a notification at 9am (a local
  notification on the phone; no server). It is moved whenever you refill, update the quantity or
  change the dosage. The first time you add a medicine, Friday says why and iOS asks whether it may
  send notifications; if you say no, the line at the top of the screen still tells you when you open
  Friday, for example *"Metformin runs out in 8 days."*
- **Quick web answers.** Ask a plain factual question none of Friday's own tools covers -
  *"what is the capital of Peru?"*, *"how many grams in an ounce?"* - or say *"search the web for
  ..."*, *"google ..."* or *"look up ... online"*. Friday searches Wikipedia and DuckDuckGo's Instant
  Answer API (both free and keyless) for the subject words of your question, and nothing else: none
  of your notes, reminders or medicines is ever added. The answer is one or two lines picked in code
  from the text that came back; if the on-device model shortens it, every number, name and date it
  writes is checked against that text and any sentence that fails is dropped. Up to three links
  under the answer open the pages in Safari. The answer is read aloud; the links are not. When
  nothing relevant comes back Friday says *"I couldn't find that"* - it never answers from the
  model's memory. These sources are an encyclopedia, so they cannot say who won last night; such a
  question gets *"I couldn't find that"* too. Questions about reminders, notes, medicines, news,
  yourself, or a follow-up to what was just said stay with Friday's own tools. Web answers work while
  Apple Intelligence is unavailable.
- **Contacts.** Say *"save Rahul 98765 43210, plumber"* (also *"save contact Rahul, rahul@example.com,
  at Acme"*, *"save Rahul's number 98765 43210"* or *"save 98765 43210 as Rahul"*). Friday writes the
  contact into your iPhone's Contacts at once - no Yes to tap - and the reply shows a card with every
  field it saved: the name, each number exactly as you said it (stored without the spaces; no country
  code is ever added), the email, the company and the note. **Undo** under it deletes that contact
  (only one Friday itself saved, by its identifier); **Edit** opens the iPhone's own contact card
  with its Edit button. Every saved field must appear in your own words - this is checked in code,
  and anything that does not is left out and named in the reply. If the name or number is missing
  Friday asks one short question (*"What name should I save 98765 43210 under?"*); *"cancel"*
  drops it.
  - **The note** ("plumber") is kept in the contact's **job title**, because the Contacts Note field
    needs an entitlement Apple only grants to reviewed App Store apps, which a free Apple ID cannot
    have.
  - **Finding.** *"What's Rahul's number?"* answers with the number, read aloud digit by digit;
    *"Rahul's email"* gives the email. *"Find the plumber"*, *"search contacts for Acme"* or *"who
    is my dentist"* lists every contact whose name (or part of it), company or note matches, each
    with **Call** and **Message** buttons. A bare *"find ..."* is a contact search only when a
    contact matches, so *"find a pharmacy"* is left alone; *"find contact ..."* always searches.
  - **Follow-ups.** After saving or finding one contact, *"add his email too: rahul@example.com"*,
    *"her number is 98765 11111"* or *"add his company Acme"* adds it to that contact, with Undo
    (which puts the contact back as it was). Contacts sometimes refuse a change to a contact that
    has a note; Friday then says so and offers Edit.
  - **Access.** The first time, iOS asks whether Friday may use Contacts, with one sentence why. If
    you say no, Friday says so and where to allow it: **Settings > Privacy & Security > Contacts >
    Friday**. With **Limited Access** (iOS 18 and later), Friday can see only the contacts you
    shared, plus the ones it saves; finding says so, with how many it can see (and their names when
    there are five or fewer), and how to share more.
- **Send a WhatsApp or a text.** Say *"WhatsApp Rahul I'm running late"* or *"text mom I'll call
  later"* (also *"message Rahul ..."*, *"send Rahul a WhatsApp saying ..."*, *"send a text to mom:
  ..."*, *"message Priya on WhatsApp ..."*). Friday finds the contact with the same lookup as
  *"what's Rahul's number?"*, shows the message in the chat, then opens it for you to tap **send**:
  - **WhatsApp** opens through WhatsApp's official click-to-chat link,
    `https://wa.me/<number>?text=<your words>`
    ([WhatsApp Help Center: how to use click to chat](https://faq.whatsapp.com/5913398998672934)),
    with the number in international form. A number saved without a country code (no `+` or `00`)
    takes the code of the iPhone's region (**Settings > General > Language & Region**), its leading
    0 dropped. If WhatsApp is not installed, Friday says so and opens nothing.
  - **A text** (*"text"*, *"SMS"*, *"message"*) opens the iPhone's own message composer with the
    contact and your words filled in; Messages decides SMS or iMessage. If the phone cannot send
    texts, Friday says so. When the composer closes, the chat says whether it was sent or cancelled.
  - **Your words are sent exactly as you said them**, without the command: never reworded by the
    model. When the model reads a wording the code did not, its words are checked in code against
    your message and nothing opens if they differ.
  - **Several matches** (*"Which Rahul?"*) or a contact with several numbers (*"Which number for
    Mom?"*) ask one short question with a button per choice; you can also say *"the second one"* or
    *"work"*. No match says so and how to save the contact. Without words (*"WhatsApp Priya"*)
    Friday asks what the message should say.
  - **Follow-up.** *"Send it to Priya too"* sends the same words to Priya, in the same app (or say
    *"... on WhatsApp"*).
  - **Nothing reads your messages** - iOS gives apps no way to - and nothing is sent without your own
    tap in WhatsApp or the composer. **Open WhatsApp again** / **Open Messages again** under the
    reply reopens it.
- **Gmail, across your accounts.** Set up once in **...** > **Gmail** (see
  [Connecting Gmail](#connecting-gmail)); then:
  - **"What did I miss?"** (also *"any important mail"*, *"check mail"*, *"check my second
    gmail"* for one account) gives a short summary of the mail that came since the last one,
    across every account: **Needs you** first, grouped by person, then other mail, in about 120
    words, with *"read N of M"* at the top. Promotions and Social are left out of it and only
    counted. Under the reply is a link for every mail listed, which opens that message in Gmail
    in its own account. Every name, date and amount is copied from the mail (its sender, subject
    and Gmail's own snippet) and checked in code; nothing is written by the model. A word that
    names no signed-in account (*"check my office gmail"*) gets *"Which account do you mean?"*.
  - **Find and open.** *"Mails from HDFC this week"*, *"did amazon mail me"*, *"hdfc payment done
    mail came?"* list what matches, newest first, each with its link; *"open the first"* fetches that
    mail and shows it. *"Show the Uber receipt"* opens the newest match at once. A mail's text is
    fetched only when you open it, shown, and never kept.
  - **Card and bill reminders from mail.** A card statement from the bank sets or updates that
    card's due reminder with the amount and date copied from the mail - *"HDFC card ending 4421 -
    Rs 12,340 due 18 Jan"*, at 9 AM three days before (a time you moved it to yourself is kept).
    The reminder the card's saved due day made for that month is the one updated, never a second.
    A payment mail (*payment received*, *thank you for your payment*, *credited to your card*)
    marks it **completed** - never deleted, so the history stays - with the amount paid in its
    title; when less than the amount due was paid, it says so and the reminder stays open. A mail
    is matched to a card by the bank that sent it and the card's last 4 digits, on the phone. When
    it is not sure - no last 4, two cards at one bank, an amount or date that does not read - it
    asks one short question with the cards to tap, and never guesses. Water, electricity, phone and
    property-tax bills from known senders (BESCOM, Tata Power, BWSSB, Airtel, Jio, BBMP and others)
    get a due reminder the same way when the mail gives a due date. Bill mail is checked when you
    open Friday (at most every 15 minutes) and before the morning notice, acting by itself and
    saying in the chat what it changed; and on *"check my bills"*, where a new reminder is set at
    once and any change to a reminder that already exists - updated, completed, part paid - is
    shown with **Yes** and **Cancel** and made only on **Yes** (**Cancel** leaves it, and that mail
    is not acted on again). One check runs at a time, so no mail is counted twice. The notice and
    *"what did I miss?"* carry one line, *"2 card bills due this week, 1 paid"*.
  - **Unpaid card bills.** Any question that names mail, a bill, due, paid, unpaid or pending -
    even with a card in it - is about bills from mail, and Friday's own rules read it, with or
    without online understanding: *"can you check if any of credit card bill that I have not paid
    in emails?"*, *"any credit card bill pending?"*, *"did I pay my HDFC card"*, *"unpaid bills in
    my mail"*, *"have I paid all my cards"*, *"check my email for card bills"*. The answer lists
    each card bill found in mail in the last 45 days - *"HDFC card ending 4421 - Rs 12,340 due 18
    Jan: unpaid"*, or *paid*, or *part paid - Rs 3,000 paid of Rs 8,200* - including bills for a
    card not saved in Documents (no reminder is set for those). *"Which bills are due this week"*,
    *"which card is due tomorrow"* list only the bills due in those days. It says plainly when no
    card bill was found, and when no mail account is signed in (with how to sign in again).
    Asking to see a card (*"show my HDFC card"*, *"what is my Amex card number"*) stays with
    Documents.
    Only a card's last 4 digits ever appear in a reply, reminder or notice, and none of it goes to
    the on-device model. Each mail is acted on once.
  - **Send.** *"Email Rahul I'll be late"* (also *"email rahul@example.com about rent: paid
    today"*) finds Rahul's email in Contacts and shows the whole email - from, to, subject and
    text - with **Yes** and **Cancel**. It is sent only on **Yes** (a typed *"yes"* works too), from
    the account you name (*"... from second"*) or the one you sent from last. Nothing is ever sent
    by itself.
  - **Who sends the most.** *"Top 5 senders in Promotions"*, *"who sends me most mail this
    month"*, *"... in my second account"* list the brands that send you the most, grouped by sending
    domain (mail from *offers@e.shop.example* counts under *shop.example*), with how many each sent
    and how many were looked at (*"counted 1,240 in Promotions"*). Every matching mail is counted
    with Gmail's own paging; the brands are picked from the headers of the newest 150 per account
    (Gmail allows one account 6,000 quota units a minute and a header read costs 20, so reading
    every header of 1,000+ mails would take minutes), then every brand picked in any account is
    counted in full in every account.
  - **Clear by sender, category and age.** *"Trash all Myntra mails in Promotions"*, *"archive
    promotions older than a month"*, *"clear social from last year"*, or the count and the clear in
    one message (*"list down 5 senders in promotion, then delete all mails from myntra in
    promotion"*). Friday counts first and shows the number and 3 sample subjects with **Yes** and
    **Cancel**; nothing moves until **Yes**. *Delete*, *trash* and *clear* move mail to Gmail's
    **Trash**, where it stays 30 days; *archive* takes it out of the inbox and leaves it in All
    Mail. Nothing is ever deleted for good: the permanent delete endpoints are never called. Changes
    go in pages of up to 1,000 (Gmail's limit per call), each with its own time limit, with
    *"Moving to Trash: 1,000 of 3,100"* beside the spinner and **Cancel** working throughout. The
    reply says exactly what was done (*"Moved 312 to Trash - recoverable for 30 days"*); if a page
    fails or the request is stopped, it says how many moved and how many did not, never all.
    **Undo** under the reply (or a typed *"undo"* straight after, or *"undo the cleanup"* later)
    puts back exactly the mail it moved, by the ids it touched - out of Trash and back into the
    inbox, or back from the archive - including any page Gmail did not answer for, which may have
    moved. A request
    that names no sender, category or age (*"delete all mails"*) is asked about, never done.
  - **What is kept on the iPhone.** One line per new mail (sender, subject, a due date or amount
    from it) - never a mail's text - in Friday's own storage, readable after the phone's first
    unlock so the morning notice can work. A line goes once it has been summarised, or after 7 days.
    The sign-in tokens and the client ID are in the iPhone's Keychain, also readable after first
    unlock and never moved to another device. **Sign out everywhere** deletes all of it.
  - **Morning notice.** Turn on **Morning mail notice** in the same screen and pick a time: a
    notification then says *"Mail summary ready - 4 need you"*. iOS decides whether Friday gets
    time in the background before it; when it does not, the notice says to open Friday, and the
    summary is built when you do.
  - **When Google ends a sign-in.** While the Google project is in *Testing*, Google ends each
    account's sign-in after 7 days (a password change does it too). Friday then says *"Sign in to
    first@example.com again"*: a line at the top of the chat opens Google's sign-in for that account
    in one tap, as does **Sign in again** in **...** > **Gmail**.
- **Photos.** Friday sorts photos into your albums and saves pictures you give it. It **never
  deletes a photo** from your library - ask it to and it says *"deleting photos is not something I
  do"*.
  - **Picking photos.** By date (*"yesterday"*, *"last week"*, *"in November"*, *"3 days ago"*), by
    kind (*screenshots*, *videos*, *selfies*), *"the last 5"*, and by album (*"the photos in Goa"*).
    *"Show the screenshots from yesterday"* shows a strip of thumbnails and the count.
  - **Albums.** *"Show my albums"* lists them with how many items each holds. *"Make an album
    called Trip"* makes an empty one at once, with Undo. *"Put the photos from yesterday into an
    album called Goa"* or *"move the last 5 screenshots to Receipts"* shows the photos, their count
    and what will happen, with **Yes** and **Cancel**; nothing changes until **Yes**, and then the
    whole command is one change to the library, so iOS asks at most once. An album that does not
    exist yet is made on **Yes**. **Move** takes the photos out of the album you picked them from
    (*"move the screenshots in Trip to Receipts"*) - only one of your own albums - and they stay in
    your library; photos not picked from an album are only added. **Undo** reverses it by photo and
    album identifiers: it takes out only the photos Friday added, puts moved ones back, and removes
    an album Friday made for them.
  - **Follow-ups.** *"Add those to Family too"* means the photos just shown or sorted.
  - **Pictures you give it.** Tap the photo button left of the message box to pick pictures with
    the iPhone's own photo picker (or paste one); they wait in the box until you tap **send**. Say
    *"save it to Receipts"* (or *"put these in the Goa album"*) and tap **Yes**. A picture already
    in your library is added to the album as it is, not copied. Any other words save the picture
    as a note (above). Sent with no words, Friday asks whether it is a note or for an album; an
    album name answers it. *"Save it to Receipts with the info"* saves the picture to Receipts and
    says how to keep its text as a note too. *"Read the text in this screenshot"* with no picture
    attached says to attach it first.
    Saving from the share sheet of other apps would need a share extension, which a free Apple ID
    cannot sign, so it is not offered.
  - **Access.** The first time, iOS asks for access to Photos with one sentence why: albums need
    **Full Access**. With **Limited Access** or none, Friday says what it cannot do and where to
    change it: **Settings > Privacy & Security > Photos > Friday**. From the Action Button, a photo
    request opens Friday for iOS's question the first time, and any add or move opens Friday on its
    Yes and Cancel.
- **Ask from the Action Button.** Put **Ask Friday** on the iPhone's Action Button (steps below).
  Press it, say what you want, and Friday does it through the same path as the chat and answers in a
  small panel, without opening the app. Anything that needs **Yes** or **Cancel** (deleting or moving
  a reminder, deleting a note, removing a medicine, adding or moving photos) opens Friday on that question instead, and
  nothing changes until you tap **Yes**. A WhatsApp or a text opens Friday, which then opens WhatsApp
  or the message composer with your words filled in (and *"Which Rahul?"* opens Friday on its
  buttons). Every exchange is added to the chat, so it is there when you next open Friday.
- **Plain questions** get a plain, short answer. Anything Friday has no tool for yet (the weather
  and so on) gets "I can't do that yet" and a list of what it can do.
- The first time you ask for or about a reminder, iOS asks whether the app may use Reminders. If you say no,
  it tells you so and where to turn it on: **Settings > Privacy & Security > Reminders > Friday**.
- If Apple Intelligence is off, still downloading its model, or not supported on the phone, Aide
  says so in one line at the top of the screen.
- **Nothing waits for ever.** While Friday works, a **Cancel** button sits by the spinner; tapping
  it stops the wait at once. Every wait has a limit: 20 seconds for the on-device model, 15 for
  Photos, Contacts, Reminders and the web, and 60 for one of iOS's permission questions (it waits
  on you reading it). When a limit runs out the spinner stops and the reply says what did not
  finish. A change to Photos cannot be stopped once begun, so if Photos has not answered in time
  Friday says so, and when Photos does answer, the chat says whether the change was made. Anything
  else that finishes after you stopped waiting shows its reply too. Reading a scan or PDF has 30
  seconds, and a whole backup or restore 5 minutes.
- **Documents.** Tap **...** then **Documents** to keep IDs (Aadhaar, PAN, passport, driving
  licence, voter ID), bank accounts, cards, health and term insurance, and bill receipts (water
  monthly, property tax yearly, others) for you and your family. Add one by scanning it with the
  camera, picking pictures or PDFs (many at once - your Adobe Scan files too), picking from Photos,
  or pasting. The text is read on the phone; code finds the numbers (Aadhaar with its check digit,
  PAN, card numbers with the Luhn check, IFSC, account and policy numbers, dates, amounts), and
  every detail kept must appear in what was read or what you typed. You confirm the kind and whose
  it is with one tap; anything code is not sure of is one short Yes/No question. The **Family list**
  holds the people documents can belong to.
- **Asking for a document.** Say *"give me my aadhar details"*, *"brother's PAN"*, *"water bill for
  November"* or *"which cards expire next month"* - typos are fine. Naming nobody means yours. The
  reply shows the details with numbers masked to the last 4 and the scan; tap it, then **Reveal**:
  Face ID every time, and the full numbers and CVV show for 5 minutes, then hide. **Share** sends
  the details as text, the file, or both; the text has full numbers only while revealed. **Copy**
  keeps a number on this iPhone only and clears it from the clipboard after 60 seconds.
  Family words work in English and Hindi: *"dad's aadhaar"* finds Papa's, *"brother's PAN"* finds
  Bhaiya's, and someone not on the Family list is still that person (*"wife's passport"* is never
  yours). *"and his aadhaar"* follows the person just shown. When several match (an old and a new
  passport, two HDFC cards) each is listed with its expiry or last 4 and Friday asks which.
  *"Remind me 1 month before my passport expires"* sets the reminder from the saved expiry date.
  *"Send bhaiya's PAN to CA"* points you to **Share** on the document, after Face ID - Friday never
  types a number into a message. Adding a document or card (*"add new card"*, *"scan papa's driving
  licence"*) always goes to the Documents form, never the chat.
- **Cards.** Number, name, bank, expiry, CVV, statement day and payment due day - never the PIN:
  *"save my card pin 4321"* is refused, nothing is kept, and the PIN is masked in the chat.
  Each card gets a reminder in Reminders 3 days before its due day (*"HDFC card payment due in 3 days"*), one
  per card per month, with no number in it. *"Which card is due this week"* is a bills question:
  with a mail account signed in, the card bills read from mail that are due this week answer it
  (see Gmail); with none, the cards' saved due days do, by name and last 4, after saying no mail
  account is signed in.
- **What never leaves its box.** ID, account and card numbers and CVVs are sealed on the phone with
  a Secure Enclave key that only Face ID (or your passcode) opens, in files with complete
  protection. Once a backup passphrase is set there is a second sealed copy on the phone for the
  weekly backup to carry; it is sealed to a key made from your passphrase, and nothing on the
  phone can open it - only typing the passphrase during a restore does. They are never sent to the on-device model, never spoken, never kept in the
  conversation's memory or a notification, and never in the notes copy. A number you type in the
  chat is masked there and not passed to the model or the web. Email passwords are not kept - those
  belong in Apple's **Passwords** app.
- **Import from your sheet.** In Excel, save the sheet as CSV (File > Save As > CSV), then
  **Documents > + > Import rows from a CSV**. Each column is matched to a field (change any you
  like); every row is confirmed like a scan. Rows that look like email passwords are skipped with a
  line saying so, and PIN or password columns are never read.
- **Cards from pictures of your sheet.** **Documents > + > Cards from pictures of a sheet**, then pick
  the 2-3 screenshots of your Google Sheet (in any order). Or send them in the chat - with "save all
  cards from these pictures" or with no words - and tap **Check and save the cards**. The pictures are
  read on the phone only; nothing read from them goes online, to the on-device model, into the chat or a
  note. You get one list: how many cards were found and how many need fixing, numbers masked to the
  last 4 and CVVs hidden until Face ID. Columns are worked out from the heading row in any order and
  under any usual name (the CSV import's rules), carried over to a screenshot with no heading row, or
  worked out from the values; change any you like. A row in two screenshots is one card; a row cut
  off at the edge is joined only when the other screenshot has it whole, else flagged. A number that
  fails its check digit or has the wrong length, an expiry that is not a month and year, or a CVV of
  the wrong length is flagged and not saved until you fix it or leave it out - no digit is ever
  changed for you. CVV and expiry have no check digit, so open a row to compare it with its picture.
  One **Yes** saves the good rows (untick any); a card already in Documents (same full number, one
  Face ID to compare) is not added again, and you are offered to fill in only what it is missing.
  The screenshots are not kept; delete them from Photos yourself, as the numbers in them are not
  protected there. **The CSV import stays, and reads more reliably than a picture** - use it when you
  can save the sheet as CSV.
- **Encrypted backup to iCloud Drive.** **...** > **Backup**: pick a folder in iCloud Drive once and
  set a passphrase. Friday says it plainly there and here: **a forgotten passphrase cannot be
  recovered - not by Friday, not by Apple.** Keep it in your password manager or on paper. Every
  week when Friday opens, and whenever you tap **Back up now** or say *"back up now"*, Friday writes
  your documents, notes (with their pictures), medicines and settings to a *Friday backup* folder
  there - only what changed. Each file is sealed with AES-256-GCM under a key made from your
  passphrase with PBKDF2-HMAC-SHA256 (600,000 iterations, a random salt). `index.txt` beside them
  lists what is in it (titles, whose, counts - no numbers). The last backup time shows in Backup and
  Documents. Numbers saved before you set the passphrase join the backup after one Face ID.
- **Restore on a new iPhone.** On first launch with nothing saved, Friday asks **Restore from
  backup?**: pick the backup folder in iCloud Drive, type the passphrase, and everything comes back.
  The self-test screen restores the backup into a scratch store - never your own - and compares the
  counts.
- **Devices.** Each iPhone with Friday writes its name and last backup into the backup folder, so
  Backup lists them. **Mark removed** on an old one: the next time Friday opens there with iCloud
  Drive reachable, it erases all of its own data. See [If an iPhone is lost or
  replaced](#if-an-iphone-is-lost-or-replaced) for one that never comes back.

Needs iOS 26 or later on an iPhone that supports Apple Intelligence (an iPhone 15 Pro or newer),
with Apple Intelligence turned on.

### Getting a natural voice

The voice the iPhone ships with is small and sounds flat. Premium and Enhanced voices are free
downloads from Apple and sound far more natural - download one once:

1. Open **Settings > Accessibility > Read & Speak** (called **Spoken Content** on some iOS versions).
2. Tap **Voices**, then **English**.
3. Pick a voice - for a natural female voice, **Zoe** or **Ava** - and tap the download button
   next to **Premium** (or **Enhanced** if there is no Premium). Use Wi-Fi: a Premium voice can be
   a few hundred MB.
4. Open Friday again. Automatic uses the new voice straight away; you can also pick it in **Voice**.

Friday's voice picker shows a one-line reminder of these steps while only standard voices are
installed. Siri's own voices cannot be used: Apple does not make them available to apps, so
Friday cannot sound exactly like Siri.

### Connecting Gmail

Friday talks to Gmail straight from the iPhone - there is no server - through a Google Cloud
project of your own. The project, its Gmail API, its sign-in screen (in *Testing*, with each of your
Gmail accounts added as a test user) and one **iOS** OAuth client are made once in the Google Cloud
console. The client has no secret, and nothing about it is in this repository.

1. In the Google Cloud console, open your iOS client and copy its **Client ID** (it ends in
   `.apps.googleusercontent.com`).
2. In Friday, tap **...** at the top right, then **Gmail**. Paste the client ID and tap **Save
   client ID**. It is kept in the iPhone's Keychain.
3. Tap **Add account**. Google's own sign-in page opens in a system sheet (never inside Friday);
   pick the account, and allow reading and sending mail. Repeat for each account.

Friday asks Google for `gmail.readonly` (read and search) and `gmail.modify` (which also lets it
send; Google lists it among the scopes `messages.send` accepts -
[users.messages.send](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/send)).
It never archives or deletes mail. Sign-in uses Google's flow for installed apps with PKCE and the
reversed client ID as the return address
([OAuth 2.0 for mobile and desktop apps](https://developers.google.com/identity/protocols/oauth2/native-app)).
**Sign out** next to an account signs that one out; **Sign out everywhere** signs out every account
and deletes every token and every mail line on the iPhone. You can also remove Friday's access from
your Google account's security page.

### Online understanding (optional)

Friday's own rules answer first, instantly and with nothing sent. A request they don't clearly
understand - including one that names two of Friday's areas, like *"check my email for card
bills"* (mail and a card), which goes online first when a token is set - can be understood by a free
online model: **Cloudflare Workers AI**, `@cf/google/gemma-4-26b-a4b-it` with thinking off, and
`@cf/meta/llama-4-scout-17b-16e-instruct` if Gemma is slow, fails or answers something that does
not check out. The online model only says what was asked; Friday's own reminders, notes, mail,
documents and contacts code does it, with the same Yes cards as always.

- **What is sent:** the words of the request, the list of things Friday can do, the date and time,
  and - only for a follow-up about reminders ("change its time to 9") - the last turn or two, and
  of those only the exchanges that were about reminders (a mail summary or a note in between is
  left out).
  Before sending, every run of 6 or more digits and anything shaped like a card, account, PAN,
  Aadhaar or phone number is replaced with a placeholder like `[N1]`, and put back on the phone
  afterwards. A request with an ID, card or account number or a PIN in it is never sent. Never a
  document, a note's text, mail, or a contact list.
- **While it checks,** "Got it, checking..." shows beside the spinner and is replaced by the answer.
- **Slow, down or out of allowance:** Gemma gets 2.5 seconds, Llama 4 Scout what is left of 4.5;
  then Friday answers with the phone's own model and rules, as before.
- Cloudflare says it does not use what Workers AI processes to train models
  ([data usage](https://developers.cloudflare.com/workers-ai/platform/data-usage/)). The free plan
  gives 10,000 neurons a day for the whole account, reset at 00:00 UTC
  ([pricing](https://developers.cloudflare.com/workers-ai/platform/pricing/)) - about 2,400 requests.

To turn it on:

1. Sign in to the [Cloudflare dashboard](https://dash.cloudflare.com) (a free account is enough).
   Your **account id** is on the account's home page (*Account details*, or *Workers AI* > *Use REST
   API*); it is 32 letters and digits.
2. Make a token limited to Workers AI only: **My Profile** > **API Tokens** > **Create Token** >
   **Custom token** > *Get started*. Name it "Friday". Under **Permissions** add **Account** >
   **Workers AI** > **Read**, and again **Account** > **Workers AI** > **Edit** (Cloudflare needs
   both to run a model - [REST API](https://developers.cloudflare.com/workers-ai/get-started/rest-api/)),
   and nothing else. Under **Account Resources** pick *Include* and your own account. Optionally add
   a TTL. **Continue to summary** > **Create Token**, and copy the token - it is shown once.
   (The dashboard's *Workers AI* template makes the same token.)
3. In Friday, tap **...** at the top right, then **Online understanding**. Paste the account id and
   the token, and tap **Save**. Both are kept in the iPhone's Keychain only, never logged, and shown
   masked to their last 4 characters. **Remove both** turns it off; with neither set, Friday works
   exactly as without it.

### If an iPhone is lost or replaced

1. On the iPhone you use now, open Friday, **...** > **Backup**, and tap **Mark removed** next to
   the old one. If the old iPhone ever opens Friday again with iCloud Drive reachable, Friday
   erases all of its data there.
2. If the old iPhone never comes back online, erase it with **Find My**: on another Apple device
   open the Find My app, or sign in at [icloud.com/find](https://www.icloud.com/find), pick the
   iPhone and choose **Erase This Device** (Apple's steps:
   [Erase a device in Find Devices on iCloud.com](https://support.apple.com/guide/icloud/erase-a-device-mmfc0ef36f/icloud)).
   The erase happens the next time it is online.
3. Remove its access to your Google account: open [myaccount.google.com](https://myaccount.google.com),
   **Security & sign-in** > **Your devices** > **Manage all devices**, pick the old iPhone and **Sign out**
   ([Google's steps](https://support.google.com/accounts/answer/3067630)).
4. Your documents are safe in the encrypted backup in iCloud Drive; restore them on the new iPhone
   with your passphrase.

## Installing it on your iPhone (from a Windows PC)

There is no App Store listing. You install Aide yourself with **AltStore**, using your own free
Apple ID. You only do steps 1 to 4 once. Steps marked *(not confirmed)* could not be confirmed
on AltStore's or Apple's own pages; follow them, but expect the wording on screen to differ slightly.

### 1. On the Windows PC: install iTunes, iCloud and AltServer

1. **iTunes.** Install iTunes for Windows. AltStore's troubleshooting guide says the Microsoft
   Store versions of iTunes and iCloud cause problems and to use *"the latest versions directly
   from Apple"*
   ([AltStore troubleshooting](https://faq.altstore.io/altstore-classic/troubleshooting-guide)).
   Apple's direct download is on
   [Apple's iTunes for Windows page](https://support.apple.com/en-us/106372).
   Note: AltStore's current Windows install page instead links the Microsoft Store version of
   iTunes ([AltStore: install on Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)).
   If the Apple download gives you trouble, use the one that page links.
2. **iCloud** *(not confirmed)*. AltStore's Windows install page now says *"iCloud is no longer
   required to install AltStore Classic on PC"*
   ([AltStore: install on Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)).
   Apple now offers iCloud for Windows only from the Microsoft Store
   ([Apple: download iCloud for Windows](https://support.apple.com/en-us/103232)); a direct
   download from Apple's website could not be found. Skip iCloud unless AltServer asks for it.
3. **AltServer.** Download AltServer for Windows from AltStore's own site
   ([AltStore: install on Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)),
   unzip `AltInstaller.zip` and run `Setup.exe`. Then search the taskbar for **AltServer**, choose
   **Run as administrator**, and allow private networks if Windows asks. A diamond-shaped AltStore
   icon appears at the bottom right of the taskbar.

### 2. Connect the iPhone and install AltStore

Source for this whole step:
[AltStore: install on Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows).

1. Connect the iPhone to the PC with a cable and unlock it. If the iPhone asks
   **Trust This Computer?**, tap **Trust** and enter your passcode.
2. Open iTunes and sign in with your Apple ID. In iTunes, select your iPhone and turn on
   **Wi-Fi sync** (needed later for refreshing over Wi-Fi).
3. Click the AltServer icon at the bottom right of the taskbar, choose **Install AltStore**, then
   your iPhone.
4. Enter your Apple ID email and password. AltStore says these are sent only to Apple.
5. Wait for AltServer's notification that it finished. If AltStore does not appear on the Home
   Screen, restart the iPhone.

### 3. On the iPhone: trust your developer profile and turn on Developer Mode

1. **Trust the profile.** Open **Settings > General > VPN & Device Management**, tap your Apple ID
   under the developer apps, then tap **Trust** and confirm
   ([Apple: trust a developer](https://support.apple.com/en-us/118254),
   [AltStore: install on Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)).
2. **Developer Mode.** Open **Settings > Privacy & Security > Developer Mode** and turn it on. Tap
   **Restart**. After the restart, swipe up, tap **Enable** and enter your passcode
   ([Apple: enabling Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device),
   [AltStore: install on Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)).

### 4. Check Apple Intelligence is on

Open **Settings > Apple Intelligence & Siri** and make sure **Apple Intelligence** is on. After you
turn it on, the phone downloads its model; keep it on Wi-Fi and charging until it finishes
([Apple: how to get Apple Intelligence](https://support.apple.com/en-us/121115),
[Apple: turn on Apple Intelligence](https://support.apple.com/guide/iphone/aside/iph3212e4900/ios)).
The Settings path is from Apple's support pages as found by search; the exact page text could not
be read *(not confirmed)*. Aide tells you at the top of its screen if Apple Intelligence is off or
still downloading.

### 5. Download Aide and open it in AltStore

1. On the iPhone, open **Safari** and go to the
   [latest release](https://github.com/mgoyal8293/pocket-aide/releases/tag/latest). No GitHub
   login is needed. Tap **pocket-aide.ipa** to download it (direct link:
   `https://github.com/mgoyal8293/pocket-aide/releases/download/latest/pocket-aide.ipa`).
2. Open **AltStore**, go to **My Apps**, tap **+** at the top, and pick `pocket-aide.ipa` from the
   Downloads folder. AltStore signs it with your Apple ID and installs it. *(not confirmed: AltStore
   says it "installs any .ipa file"
   ([AltStore PAL vs Classic](https://faq.altstore.io/altstore-pal-v.-altstore-classic)), but no
   AltStore page found describes the **+** button. AltServer on the PC also has a
   **Sideload .ipa...** menu item, shown by holding **Shift** while clicking its icon.)*
   AltServer must be running on the PC, on the same Wi-Fi, when you do this.
3. **Aide** appears on the Home Screen. The first time you ask for a reminder, allow Reminders
   access with **Full Access**. The first time you add a medicine, allow notifications so Friday
   can tell you when one is about to run out.

A free Apple ID can have only 3 sideloaded apps active at a time
([AltStore: activating apps](https://faq.altstore.io/altstore-classic/activating-apps)).

### 6. Every 7 days: refresh

Apps installed with AltStore stop opening after 7 days unless they are refreshed
([AltStore: getting started](https://faq.altstore.io/altstore-classic/your-altstore)).

- Leave **AltServer running** on the PC (AltStore recommends starting it with the computer) and keep
  the PC and iPhone on the **same Wi-Fi**. AltStore then refreshes in the background
  ([AltStore: getting started](https://faq.altstore.io/altstore-classic/your-altstore),
  [AltStore troubleshooting](https://faq.altstore.io/altstore-classic/troubleshooting-guide)).
- To refresh manually, open AltStore > **My Apps** > **Refresh All**. Without Wi-Fi, plug the iPhone
  into the PC with the cable and refresh.

### Put Friday on the Action Button (iPhone 15 Pro or later)

Do this once, after Friday is installed and has been opened at least once.

1. Open **Settings > Action Button**
   ([Apple: run shortcuts with the Action button](https://support.apple.com/guide/shortcuts/run-shortcuts-with-the-action-button-apdfea15680b/ios)).
2. Swipe to **Shortcut**, then tap **Choose a Shortcut** under it. If nothing is chosen there, the
   button does nothing
   ([Apple: use and customize the Action button](https://support.apple.com/guide/iphone/use-and-customize-the-action-button-iphe89d61d66/ios)).
3. Pick **Ask Friday**, listed under **Friday**.
4. Press and hold the Action Button. Friday asks *"What would you like?"*; say what you want, for
   example *"what's due today"* or *"note bought engine oil"*.

What to expect:

- There is no Siri phrase to learn; the button is the way in. (iOS lists an app's action there only
  if it has one Siri phrase, so Friday's is just its name, *"Friday"*.)
- The phone must be unlocked.
- The answer appears in a small panel and is read out where iOS speaks it; a list is shown with only
  its count read, as in the chat.
- Friday comes to the front only when it must: a question waiting for **Yes** or **Cancel**; a
  WhatsApp or a text to open; the
  first reminder request, so iOS can ask for Reminders access; or if iOS could not ask you for the
  request, in which case Friday opens with the mic already listening. That listening, started by
  the Action Button, still sends what you said by itself when you stop; the mic you tap in the
  message box only types.
- If iOS shows a text box instead of listening, tap the mic on the keyboard and speak.

### Updating Aide

Every change merged into `main` publishes a new `pocket-aide.ipa` on the same
[latest release](https://github.com/mgoyal8293/pocket-aide/releases/tag/latest). Download it again
and install it the same way as in step 5.

## How it is built

There is no Mac in this project. GitHub Actions builds everything on a macOS runner:

- `project.yml` describes the Xcode project; CI generates `PocketAide.xcodeproj` from it with
  [XcodeGen](https://github.com/yonaskolb/XcodeGen). The `.xcodeproj` is never committed.
- On every push and pull request, CI builds the app, runs the unit tests on an iOS simulator, and
  archives and packages an unsigned `pocket-aide.ipa` to prove it still packages.
- On every push to `main`, CI also replaces `pocket-aide.ipa` on the `latest` release.
- **The app icon** is drawn in `Design/AppIcon` as three SVGs: light, dark and tinted (the tinted
  one is grayscale; iOS colours it). CI renders each into a 1024 px PNG with `rsvg-convert`
  (`Design/AppIcon/render.sh`) inside `Aide/Assets.xcassets/AppIcon.appiconset`, a single-size
  icon with Any, Dark and Tinted appearances, and checks the packaged app carries it. The PNGs are
  never committed, so to change the icon, change the SVGs.

Code layout:

| Folder | What is in it |
|---|---|
| `Aide/App` | App entry point, settings, the AltStore refresh countdown |
| `Aide/Chat` | The chat screen and its view model, which also answers the Action Button's requests; the message box's text view, whose Paste also takes pictures |
| `Aide/Intents` | "Ask Friday", the action for the Action Button, and its one App Shortcut |
| `Aide/Model` | The on-device model session, its instructions, availability messages, the quick-command parser and the tool router |
| `Aide/Notes` | Notes: the store (a JSON file in Application Support), the backwards date reader, matching, answers, the weekly copy; notes from pictures - the picture files, Vision text reading, the code, amount and date finders and their check against the text, the linked reminder, finding and deleting |
| `Aide/News` | News: the feed parser (Foundation's `XMLParser`, RSS and Atom), the fetcher with its 15-minute cache, the sources list, Google News addresses, the topic filter, duplicate removal, and the model's pick by numbers |
| `Aide/SelfTest` | The on-phone self-test screen, with the Conversation check |
| `Aide/Conversation` | The conversation scenarios (one JSON file per capability), their runner, the stores in memory they run against, and the scripted stand-in model |
| `Aide/Tools` | One file per tool, and `ToolRegistry.swift`, the one place tools are registered |
| `Aide/Reminders` | Due-date checks, the EventKit reminder store (with repeats), and the code that reads reminder requests, drafts, corrections and listings (`ReminderWords`, `ReminderRequest`, `ReminderDesk`) |
| `Aide/Medicines` | The medicine planner: its arithmetic (`MedicineMaths`), the store on the phone, the conversation and the refill notifications |
| `Aide/Contacts` | Contacts: the store over the Contacts framework, the reader for "save Rahul ...", the check that every field is in the owner's words, finding, Undo, the system contact card for Edit, and `ContactLookup` - find contacts by name with their numbers, for features that reach someone |
| `Aide/Messages` | Sending a WhatsApp or a text: the reader for "WhatsApp Rahul ..." and "text mom ...", the wa.me link and the international number for it, the several-matches question, and the system message composer |
| `Aide/Photos` | Photos: the store over PhotoKit (one change block per command, no way to delete a photo), the reader for "move the last 5 screenshots to Receipts", picking by date, kind, album or count, the Yes card, Undo, and reading pictures from the photo picker |
| `Aide/Documents` | Documents: the kinds and fields, the vault (Secure Enclave-sealed numbers, files with complete protection), the number, date and amount finders and the never-invent check, reading scans and PDFs, the typo-tolerant request reader, the chat replies with masked numbers, Reveal, Share and Copy, card due reminders, the CSV import, cards from pictures of a sheet (Vision's table reader on the phone, the layout of read words into rows and columns, the checks and the one-Yes save), and the Documents screens |
| `Aide/Backup` | The encrypted backup: PBKDF2 and AES-GCM, the picked iCloud Drive folder, the incremental backup, restore, the device list and the wipe of a removed install, and the Backup screen |
| `AideTests` | Unit tests (nothing in them needs the model or the network); `AideTests/Feeds` holds the sample RSS, Atom and HTML pages the news tests read |

To add a capability: add a tool file under `Aide/Tools` and one line in `ToolRegistry.swift`.

### Conversation scenarios

`Aide/Conversation/Scenarios` holds the QA catalogue's 225 conversation scenarios (S-001 to S-225),
one JSON file per capability, with their catalogue ids. Each scenario lists its setup (reminders,
notes, contacts, web pages, pictures' text), its turns - what he types, taps, or speaks into the
message box with the mic (then checked: what the box holds, and that nothing was sent) - and what must be
true after each turn: words in the reply, a Yes / Cancel card or none, and what the reminder, note,
contact and album stores hold. `ScenarioRunner` plays every turn through `AideSession`, the real
request path, against stores in memory and the fixed clock Tuesday 15 December 2026, 10:00 AM in
India. Every turn is also checked for the must-nevers: no "tap Yes" without a card, no "Cancelled"
he did not ask for, and nothing deleted, moved or completed without a Yes - mail moved to Trash or
archived included. Regressions and new requests found later carry R- ids on top of the catalogue's;
`mail-cleanup.json` holds the mailbox cleanup ones, his own sentence among them, against a made-up
mailbox (`many` in the setup makes a run of messages from one sender).

The model is replaced by a scripted stand-in: each turn says what a small model plausibly does with
the message (the tool it calls and the words it says), and a message with no script gets "Sure." -
so a scenario passes only when Friday's code makes it pass. On the phone, **Run conversation check**
plays the same scenarios through the real on-device model instead.

A scenario is `pending` only when the capability it tests is not on main at all: documents,
cards, Gmail, weather forecasts and the medicine dose log ("did I take it", "taken"). It is kept
but not counted. A scenario that mixes something on main with something that is not is counted. One is
`disputed` when its expectation conflicts with a decision already made; it is run, and counted as
failed. CI fails below 95% of the counted scenarios, if any scenario marked as failed on the owner's
phone does not pass, or if one in `passed-before.txt` stops passing; the job summary and the step
"Conversation scenario summary" list every id with pass, fail or pending.
