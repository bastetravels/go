#!/usr/bin/env python3
"""Build the Pune area pages and the extra Maharashtra route pages.

Pune area pages   -> /cab-service-<area>-pune/index.html   ("cab service in Hinjewadi" ...)
Maharashtra routes -> /pune-to-<place>-cab.html              ("Pune to Pandharpur cab" ...)

They reuse the header, footer, fragments and pricing of build_landing_pages.py, so they
look exactly like the rest of the site. Distances and drive times are approximate road
figures and are labelled as such on every page. Edit the data below and re-run:

    python3 scripts/build_seo_pages.py
    python3 scripts/update-sitemap.py
"""
import html
import json
import re
import sys
import pathlib

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import build_landing_pages as L  # noqa: E402

SITE, ROOT, BIZ = L.SITE, L.ROOT, L.BIZ
R5, R7, MIN_KM = L.RATE_5, L.RATE_7, L.MINIMUM_KM


def ic(name):
    return f'<svg class="ic" aria-hidden="true"><use href="/assets/img/icons.svg#{name}"/></svg>'


def inr(n):
    return '₹' + L.format_inr(n)


def one_way(km):
    billable = max(km, MIN_KM)
    return billable * R5, billable * R7


# ─── Pune areas ─────────────────────────────────────────────────────

AREAS = [
    dict(slug='hinjewadi', name='Hinjewadi', zone='West Pune · IT hub',
         intro='Hinjewadi is home to the Rajiv Gandhi Infotech Park, and most of our Hinjewadi bookings are for people working or living around Phases 1, 2 and 3. We pick up from office gates, Maan, Marunji, Blue Ridge and the townships along the Hinjewadi–Wakad road.',
         nearby='Rajiv Gandhi Infotech Park (Phases 1–3), Maan, Marunji, Blue Ridge, Megapolis, Wakad and Tathawade',
         tip='The Mumbai–Pune Expressway is close to Hinjewadi through Wakad and Tathawade, which makes Hinjewadi one of the quickest starting points for Mumbai, Lonavala and Mumbai Airport. Shift-change hours inside the IT park are slow, so we plan pickups around them.',
         dist=[('Pune Airport (Lohegaon)', '30 km'), ('Pune Station', '22 km'), ('Mumbai', '145 km'), ('Mumbai Airport T2', '150 km'), ('Lonavala', '55 km'), ('Shirdi', '200 km')],
         trips=[('/pune-to-mumbai-airport/', 'Hinjewadi to Mumbai Airport'), ('/pune-to-mumbai-cab.html', 'Hinjewadi to Mumbai'), ('/pune-to-lonavala-cab.html', 'Hinjewadi to Lonavala'), ('/corporate-employee-transport/', 'Employee pickup and drop')]),
    dict(slug='kharadi', name='Kharadi', zone='East Pune · IT hub',
         intro='Kharadi has grown around EON IT Park and World Trade Center Pune, with large residential towers along the Kharadi bypass. It is a short drive from our Hadapsar base and from Pune Airport, so Kharadi pickups are among our fastest.',
         nearby='EON IT Park, World Trade Center Pune, Kharadi bypass, Chandan Nagar, Wagholi and Viman Nagar',
         tip='Kharadi sits on Nagar Road, which is the direct road out of Pune towards Ahmednagar, Shirdi and Aurangabad. Pune Airport is about 8 km away, so we suggest leaving 60 to 75 minutes before you need to be at the terminal at peak hours.',
         dist=[('Pune Airport (Lohegaon)', '8 km'), ('Pune Station', '10 km'), ('Shirdi', '180 km'), ('Ahmednagar', '110 km'), ('Mumbai', '165 km'), ('Aurangabad', '230 km')],
         trips=[('/pune-airport-taxi/', 'Kharadi to Pune Airport'), ('/pune-to-shirdi-cab.html', 'Kharadi to Shirdi'), ('/pune-to-mumbai-airport/', 'Kharadi to Mumbai Airport'), ('/corporate-employee-transport/', 'Employee transport')]),
    dict(slug='hadapsar', name='Hadapsar', zone='East Pune · our base',
         intro='Baste Travels is based in Hadapsar, so this is where our cars and drivers start their day. Hadapsar, Amanora, SP Infocity, Fursungi and the Solapur Road belt get the quickest confirmations and pickups, including early-morning and late-night trips.',
         nearby='Amanora Park Town, Magarpatta City, SP Infocity, Fursungi, Manjri, Kondhwa and Mundhwa',
         tip='Hadapsar is on the Pune–Solapur highway, which makes it a natural start for Solapur, Pandharpur, Tuljapur and Akkalkot. Pune Airport is about 13 km away and Pune Station about 9 km.',
         dist=[('Pune Airport (Lohegaon)', '13 km'), ('Pune Station', '9 km'), ('Pandharpur', '200 km'), ('Solapur', '240 km'), ('Mumbai', '165 km'), ('Mahabaleshwar', '125 km')],
         trips=[('/pune-to-pandharpur-cab.html', 'Hadapsar to Pandharpur'), ('/pune-to-solapur-cab.html', 'Hadapsar to Solapur'), ('/pune-airport-taxi/', 'Hadapsar to Pune Airport'), ('/car-rental-pune/', 'Local 8 hr / 12 hr rental')]),
    dict(slug='magarpatta', name='Magarpatta City', zone='East Pune · IT hub',
         intro='Magarpatta City and Cybercity are minutes from our Hadapsar base. We run regular office pickups, airport transfers and weekend outstation trips for people living and working in Magarpatta, Amanora and the surrounding societies.',
         nearby='Magarpatta Cybercity, Seasons Mall, Amanora Mall, Mundhwa, Kharadi and Koregaon Park',
         tip='For Pune Airport, plan about 30 to 45 minutes from Magarpatta depending on the time of day. For Mumbai and Lonavala we usually head across the city to the Expressway, so early starts save a lot of time.',
         dist=[('Pune Airport (Lohegaon)', '11 km'), ('Pune Station', '9 km'), ('Mumbai', '165 km'), ('Mumbai Airport T2', '170 km'), ('Lonavala', '75 km'), ('Mahabaleshwar', '125 km')],
         trips=[('/pune-airport-taxi/', 'Magarpatta to Pune Airport'), ('/pune-to-mumbai-airport/', 'Magarpatta to Mumbai Airport'), ('/pune-to-mahabaleshwar-cab.html', 'Magarpatta to Mahabaleshwar'), ('/monthly-car-rental-pune/', 'Monthly car rental')]),
    dict(slug='wakad', name='Wakad', zone='West Pune',
         intro='Wakad sits between Hinjewadi and the Mumbai–Bengaluru highway, with Pimple Saudagar, Rahatani and Tathawade next door. Families and IT professionals in Wakad book us mostly for Mumbai Airport, Lonavala and weekend trips.',
         nearby='Phoenix Mall of the Millennium, Pimple Saudagar, Rahatani, Tathawade, Punawale and Hinjewadi',
         tip='Wakad is one of the closest parts of Pune to the Mumbai–Pune Expressway, so Mumbai, Mumbai Airport and Lonavala trips start quickly from here.',
         dist=[('Pune Airport (Lohegaon)', '25 km'), ('Pune Station', '18 km'), ('Mumbai', '140 km'), ('Mumbai Airport T2', '145 km'), ('Lonavala', '50 km'), ('Nashik', '205 km')],
         trips=[('/pune-to-mumbai-airport/', 'Wakad to Mumbai Airport'), ('/pune-to-lonavala-cab.html', 'Wakad to Lonavala'), ('/pune-to-mumbai-cab.html', 'Wakad to Mumbai'), ('/pune-to-nashik-cab.html', 'Wakad to Nashik')]),
    dict(slug='baner', name='Baner', zone='West Pune',
         intro='Baner, Balewadi and Aundh are busy residential and office areas in west Pune. We pick up from homes, Balewadi High Street, the offices along Baner Road and the hotels near the Mumbai–Bengaluru highway.',
         nearby='Balewadi High Street, Baner Road, Aundh, Pashan, Sus Road and Balewadi Stadium',
         tip='Baner joins the Mumbai–Bengaluru highway at the Baner–Balewadi stretch, which gives a quick run to the Expressway for Mumbai and Lonavala, and south towards Satara and Mahabaleshwar.',
         dist=[('Pune Airport (Lohegaon)', '20 km'), ('Pune Station', '11 km'), ('Mumbai', '145 km'), ('Lonavala', '55 km'), ('Mahabaleshwar', '120 km'), ('Satara', '115 km')],
         trips=[('/pune-to-mumbai-cab.html', 'Baner to Mumbai'), ('/pune-to-mahabaleshwar-cab.html', 'Baner to Mahabaleshwar'), ('/pune-airport-taxi/', 'Baner to Pune Airport'), ('/car-rental-pune/', 'Car rental with driver')]),
    dict(slug='viman-nagar', name='Viman Nagar', zone='Airport belt',
         intro='Viman Nagar is the closest residential area to Pune Airport. Hotels, Symbiosis, Phoenix Marketcity and the towers around Nagar Road keep us busy here with airport runs, business guests and outstation trips.',
         nearby='Pune Airport, Phoenix Marketcity, Symbiosis, Kalyani Nagar, Yerawada and Lohegaon',
         tip='The terminal is only about 4 km away, but the airport approach can be slow at peak times. For Shirdi and Ahmednagar, Viman Nagar is right on the way out of the city via Nagar Road.',
         dist=[('Pune Airport (Lohegaon)', '4 km'), ('Pune Station', '8 km'), ('Shirdi', '185 km'), ('Mumbai', '160 km'), ('Mumbai Airport T2', '165 km'), ('Nashik', '210 km')],
         trips=[('/pune-airport-taxi/', 'Viman Nagar to Pune Airport'), ('/pune-to-shirdi-cab.html', 'Viman Nagar to Shirdi'), ('/pune-to-mumbai-airport/', 'Viman Nagar to Mumbai Airport'), ('/corporate-employee-transport/', 'Guest and employee transfers')]),
    dict(slug='pimpri-chinchwad', name='Pimpri-Chinchwad', zone='PCMC',
         intro='We serve all of Pimpri-Chinchwad: Pimpri, Chinchwad, Akurdi, Nigdi, Bhosari, Ravet and Moshi, including the MIDC industrial areas. Factory visits, family trips and Expressway runs to Mumbai make up most of our PCMC bookings.',
         nearby='Pimpri, Chinchwad, Akurdi, Nigdi, Bhosari MIDC, Ravet, Moshi, Chakan and Talegaon',
         tip='PCMC sits right at the Pune end of the Mumbai–Pune Expressway, so Lonavala and Mumbai are quick from here. For Pune Airport, we route through Alandi Road or the city depending on traffic.',
         dist=[('Pune Airport (Lohegaon)', '20 km'), ('Pune Station', '17 km'), ('Mumbai', '135 km'), ('Lonavala', '45 km'), ('Bhimashankar', '100 km'), ('Nashik', '195 km')],
         trips=[('/pune-to-lonavala-cab.html', 'PCMC to Lonavala'), ('/pune-to-mumbai-cab.html', 'PCMC to Mumbai'), ('/pune-to-bhimashankar-cab.html', 'PCMC to Bhimashankar'), ('/corporate-employee-transport/', 'Factory and office transport')]),
    dict(slug='kothrud', name='Kothrud', zone='South-west Pune',
         intro='Kothrud, Karve Nagar, Warje and Bavdhan form one of Pune\'s largest residential belts. Families here book us for weddings, temple trips, Konkan holidays and airport runs.',
         nearby='Karve Nagar, Warje, Bavdhan, Erandwane, Paud Road and Chandni Chowk',
         tip='Chandni Chowk connects Kothrud straight to the Mumbai–Bengaluru highway, so Mumbai, Satara, Mahabaleshwar and the Konkan coast are all easy starts from here.',
         dist=[('Pune Airport (Lohegaon)', '18 km'), ('Pune Station', '9 km'), ('Mumbai', '150 km'), ('Mahabaleshwar', '115 km'), ('Alibaug', '145 km'), ('Kolhapur', '225 km')],
         trips=[('/pune-to-mahabaleshwar-cab.html', 'Kothrud to Mahabaleshwar'), ('/pune-to-alibaug-cab.html', 'Kothrud to Alibaug'), ('/pune-to-kolhapur-cab.html', 'Kothrud to Kolhapur'), ('/pune-airport-taxi/', 'Kothrud to Pune Airport')]),
]

# ─── Maharashtra routes from Pune ───────────────────────────────────

ROUTES = [
    dict(slug='pandharpur', name='Pandharpur', km=205, time='4–4.5 hr', via='the Solapur highway and Indapur', icon='temple',
         why='Pandharpur is the home of the Vitthal–Rukmini temple on the banks of the Chandrabhaga. Families travel from Pune all year, and in huge numbers around Ashadhi and Kartiki Ekadashi.',
         notes=['Darshan queues are long on Ekadashi and weekends. An early start from Pune helps.', 'During the Ashadhi wari, some roads near Pandharpur are closed. Book early and we will plan the route with you.', 'A same-day round trip works well; overnight stays for darshan are common too.'],
         stops='Indapur, Tembhurni, and Akluj on the way back if you want a stop'),
    dict(slug='alibaug', name='Alibaug', km=145, time='3.5–4 hr', via='the Expressway, Khopoli and Pen', icon='beach',
         why='Alibaug is the nearest Konkan beach town to Pune, with Alibaug, Varsoli, Kihim, Nagaon and Akshi beaches and Kolaba Fort just off the shore.',
         notes=['Weekends and long holidays are busy on the Pen–Alibaug road; leave early.', 'Kolaba Fort is reachable on foot only at low tide; check the tide times before you go.', 'Many travellers combine Alibaug with Kashid or Murud-Janjira.'],
         stops='Khopoli, Pen, and Kihim or Nagaon beach'),
    dict(slug='ratnagiri', name='Ratnagiri', km=300, time='6.5–7.5 hr', via='Satara, Karad, the Kumbharli ghat and Chiplun', icon='beach',
         why='Ratnagiri is the heart of the Konkan coast, known for Alphonso mangoes, Ratnadurg Fort, Bhatye beach and the Thibaw Palace.',
         notes=['Ghat roads are slower in heavy monsoon rain; we plan extra time from June to September.', 'Ganpatipule is about 25 km from Ratnagiri, so the two are easy to combine.', 'Mango season (April–May) is the busiest time to visit.'],
         stops='Satara, Karad, Chiplun and the Parshuram temple'),
    dict(slug='ganpatipule', name='Ganpatipule', km=330, time='7–8 hr', via='Satara, Karad, Chiplun and Ratnagiri', icon='beach',
         why='Ganpatipule is famous for its seaside Swayambhu Ganpati temple and a long, clean beach. It is one of the most popular Konkan holidays from Pune.',
         notes=['The temple is busiest on Sankashti Chaturthi and during Ganeshotsav.', 'Ratnagiri town is only about 25 km away for Ratnadurg Fort and the mango markets.', 'An overnight stay makes the long drive worthwhile; most travellers stay two nights.'],
         stops='Chiplun, Ratnagiri and Aare-Ware beach'),
    dict(slug='bhimashankar', name='Bhimashankar', km=110, time='3–3.5 hr', via='Rajgurunagar (Khed), Wada and the Bhimashankar ghat', icon='temple',
         why='Bhimashankar is one of the twelve Jyotirlingas, set in the Sahyadri forests of the Bhimashankar Wildlife Sanctuary. It is a popular day trip from Pune, especially in the monsoon.',
         notes=['The last stretch is a ghat road; in the monsoon it is beautiful but slow and foggy.', 'Mondays in Shravan and Mahashivratri bring very large crowds.', 'A same-day round trip from Pune is easy.'],
         stops='Rajgurunagar, Manchar and the Dimbhe dam viewpoint'),
    dict(slug='trimbakeshwar', name='Trimbakeshwar', km=240, time='5–5.5 hr', via='the Pune–Nashik highway and Nashik', icon='temple',
         why='Trimbakeshwar, near Nashik, is one of the twelve Jyotirlingas and the source of the Godavari. Many families combine it with Nashik and Shirdi.',
         notes=['Special pujas such as Narayan Nagbali are booked in advance with the temple priests.', 'Combining Trimbakeshwar with Nashik and Shirdi makes a good 2-day trip.', 'Shravan Mondays and Mahashivratri are the busiest days.'],
         stops='Sangamner, Sinnar and Nashik'),
    dict(slug='tuljapur', name='Tuljapur', km=290, time='5.5–6 hr', via='the Pune–Solapur highway and Solapur', icon='temple',
         why='Tuljapur is home to the Tulja Bhavani temple, the family deity of many Maharashtrian families and one of the Shakti Peethas of Maharashtra.',
         notes=['Navratri is the busiest time; book early.', 'Pandharpur and Akkalkot are easy to combine on a 2-day trip.', 'Solapur is on the way for a meal or a night stop.'],
         stops='Indapur, Solapur and Akkalkot'),
    dict(slug='ashtavinayak', name='Ashtavinayak', km=650, time='2 days', via='Morgaon, Siddhatek, Pali, Mahad, Theur, Lenyadri, Ozar and Ranjangaon', icon='temple',
         title='Ashtavinayak Darshan Cab from Pune', round=True,
         why='The Ashtavinayak yatra covers the eight Swayambhu Ganpati temples around Pune and Raigad. Most families complete it in two days with one night stay, by car with a driver who knows the circuit.',
         notes=['The usual order starts and ends at Morgaon; we plan the order with you based on where you stay overnight.', 'Food and stay for the driver on overnight trips are agreed at booking.', 'The full circuit is roughly 650–700 km; you pay for the actual kilometres driven.'],
         stops='Morgaon, Siddhatek, Pali, Mahad, Theur, Lenyadri, Ozar, Ranjangaon'),
]


# ─── Page assembly ──────────────────────────────────────────────────

def render(url, title, desc, crumbs, body, ld, dest, active='services'):
    head, top, foot = L.load_template()
    if active == 'routes':
        top = top.replace('<a href="/services.html" class="active">Services</a>', '<a href="/services.html">Services</a>', 1)
        top = top.replace('<a href="/routes.html">Routes</a>', '<a href="/routes.html" class="active">Routes</a>', 1)
    head = re.sub(r'<title>.*?</title>', f'<title>{title}</title>', head)
    head = re.sub(r'(<meta (?:name="description"|property="og:description"|name="twitter:description") content=")[^"]*', lambda m: m.group(1) + desc, head)
    head = re.sub(r'(<meta (?:property="og:title"|name="twitter:title") content=")[^"]*', lambda m: m.group(1) + html.escape(html.unescape(title), quote=True), head)
    head = re.sub(r'(<link rel="canonical" href=")[^"]*', lambda m: m.group(1) + url, head)
    head = re.sub(r'(<meta property="og:url" content=")[^"]*', lambda m: m.group(1) + url, head)
    items = [{"@type": "ListItem", "position": i + 1, "name": n, "item": u} for i, (n, u) in enumerate(crumbs)]
    ld = [{"@context": "https://schema.org", "@type": "BreadcrumbList", "itemListElement": items}] + ld
    head += ''.join(f'<script type="application/ld+json">{json.dumps(x, ensure_ascii=False, separators=(",", ":"))}</script>\n' for x in ld) + '</head>\n'
    trail = ''.join(f'<li><a href="{u.replace(SITE, "") or "/"}">{n}</a></li><li class="sep">›</li>' for n, u in crumbs[:-1])
    crumb = f'<section id="main" class="breadcrumb"><div class="container"><ol>{trail}<li class="current" aria-current="page">{crumbs[-1][0]}</li></ol></div></section>\n'
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(head + top + crumb + body + '\n' + foot, encoding='utf-8')


def faq_ld(faqs):
    return {"@context": "https://schema.org", "@type": "FAQPage", "mainEntity": [
        {"@type": "Question", "name": html.unescape(q), "acceptedAnswer": {"@type": "Answer", "text": html.unescape(a)}} for q, a in faqs]}


def area_page(a):
    name, url = a['name'], f"{SITE}/cab-service-{a['slug']}-pune/"
    title = f'Cab Service in {name}, Pune | Outstation &amp; Airport Taxi | Baste Travels'
    desc = f'Cab service in {name}, Pune with verified drivers: Pune Airport, Mumbai Airport and outstation trips across Maharashtra at ₹{R5}/km (5-seater) / ₹{R7}/km (7-seater). 24×7 on WhatsApp +91 75079 58364.'
    rows = [[d, k, ''] for d, k in a['dist']]
    faqs = [
        (f'Do you provide cabs in {name}?', f'Yes. We pick up from anywhere in {name} and nearby areas such as {a["nearby"].split(", ")[0]} and {a["nearby"].split(", ")[1]}, 24×7. Call or WhatsApp +91 75079 58364 with your pickup point and time.'),
        (f'What is the outstation cab fare from {name}?', f'Outstation trips are ₹{R5}/km for a 5-seater and ₹{R7}/km for a 7-seater, with a {MIN_KM} km minimum billing ({inr(R5 * MIN_KM)} / {inr(R7 * MIN_KM)}). Tolls and parking are paid separately as actuals.'),
        (f'How far is Pune Airport from {name}?', f'About {a["dist"][0][1]} by road, depending on your exact address and the route. We suggest a pickup time based on the time of day and your flight.'),
        ('Can I get a GST invoice?', 'Yes. Share your company name and GSTIN at booking and we issue a GST invoice, which is useful for company travel and corporate guests.'),
    ]
    links = ''.join(f'<li><a href="{u}">{t}</a></li>' for u, t in a['trips'])
    body = L.hero(
        f'{ic("pin")} {a["zone"]}',
        f'Cab Service in {name}, <span class="hl">Pune</span>',
        f'Verified drivers, clean AC cars and one flat outstation rate: ₹{R5}/km (5-seater) / ₹{R7}/km (7-seater). Airport runs, outstation trips and local rental from {name}, 24×7.',
        [('24×7', 'Pickups'), (f'~{a["dist"][0][1]}', 'To Pune Airport'), (f'₹{R5} / ₹{R7}', '5 / 7-seater per km'), ('4–17', 'Seats')],
        'WhatsApp for a cab', f'Hi Baste Travels, I need a cab from {name}, Pune',
        L.quick_form(f'Book a cab from {name}', 'We reply on WhatsApp in minutes', ['One-Way Outstation', 'Round Trip', 'Airport Transfer', 'Local Full-Day Rental'], f'{name}, Pune', ''),
    ) + L.article(f'''
<h2>Cabs from {name}, booked in minutes</h2>
<p>{a["intro"]}</p>
<p><strong>Areas we cover nearby:</strong> {a["nearby"]}.</p>
<div class="highlight-box"><p><strong>Good to know:</strong> {a["tip"]}</p></div>
<h2>Distances from {name}</h2>
''' + L.table(['Destination', 'Approx. distance', ''], rows, 'Road distances are approximate and depend on your exact address and route.') + f'''
<h2>Popular trips from {name}</h2>
<ul>{links}</ul>
<p>Outstation trips anywhere in Maharashtra are billed at a flat ₹{R5}/km (5-seater) or ₹{R7}/km (7-seater) with a {MIN_KM} km minimum. Tolls and parking are extra. Airport and local fares are quoted for your exact pickup on WhatsApp.</p>
''') + L.section('Why Baste Travels', f'What every trip from {name} <span class="hl">includes</span>', L.features([
        (ic('badge'), 'Verified driver', 'Police-verified drivers with a commercial licence.'),
        (ic('snow'), 'Clean AC car', 'Cleaned before every trip. AC is always included.'),
        (ic('ban'), 'No alcohol, no smoking', 'A strict code for every driver on every trip.'),
        (ic('receipt'), 'Clear fare', 'Fare and inclusions confirmed before you travel.'),
    ]), alt=True) + L.faq(faqs) + L.related([
        ('/pune-airport-taxi/', 'Pune Airport Taxi', 'Pickups and drops at Lohegaon'),
        ('/outstation-cab-service-pune/', 'Outstation Cabs', f'₹{R5}/km (5-seater) / ₹{R7}/km (7-seater)'),
        ('/car-rental-pune/', 'Car Rental in Pune', 'Local 8 hr / 12 hr hire'),
        ('/routes.html', 'All routes', 'Fares across Maharashtra'),
    ]) + L.cta(f'Need a cab in {name}?', 'Call or WhatsApp now. We confirm the car, driver and fare in minutes.', f'Hi Baste Travels, I need a cab from {name}, Pune')
    ld = [{"@context": "https://schema.org", "@type": "Service", "name": f"Cab service in {name}, Pune", "serviceType": "Taxi and cab service",
           "url": url, "description": html.unescape(desc), "provider": {"@id": BIZ},
           "areaServed": {"@type": "Place", "name": f"{name}, Pune", "containedInPlace": {"@type": "City", "name": "Pune"}}}, faq_ld(faqs)]
    render(url, title, desc, [('Home', f'{SITE}/'), ('Services', f'{SITE}/services.html'), (f'Cab service in {name}', url)], body, ld,
           ROOT / f"cab-service-{a['slug']}-pune" / 'index.html')
    return url, f'cab service in {name}'


def route_page(r):
    name, km, url = r['name'], r['km'], f"{SITE}/pune-to-{r['slug']}-cab.html"
    f5, f7 = one_way(km)
    is_tour = r.get('round')
    # A circuit's km already is the whole trip; a normal route doubles for the return.
    round_km = km if is_tour else km * 2
    rt5, rt7 = max(round_km, MIN_KM) * R5, max(round_km, MIN_KM) * R7
    heading = r.get('title', f'Pune to {name} Cab')
    title = (f'{heading} | {inr(rt5 if is_tour else f5)} onwards | Baste Travels')
    desc = (f'{heading} with a verified driver. ~{km} km, {r["time"]}, ₹{R5}/km (5-seater) / ₹{R7}/km (7-seater), tolls and parking extra. Book 24×7 on WhatsApp +91 75079 58364.')
    fare_rows = ([['Full circuit (~650–700 km)', f'{inr(rt5)} onwards', f'{inr(rt7)} onwards']] if is_tour else [
        [f'One way (~{km} km, billed {max(km, MIN_KM)} km)', inr(f5), inr(f7)],
        [f'Round trip (~{round_km} km)', inr(rt5), inr(rt7)],
    ])
    faqs = [
        (f'What is the {heading.lower()} fare?', (f'The Ashtavinayak circuit is billed on actual kilometres at ₹{R5}/km (5-seater) or ₹{R7}/km (7-seater). For about {km} km that is {inr(rt5)} / {inr(rt7)}, with tolls and parking extra.' if is_tour else
            f'One way is {inr(f5)} for a 5-seater and {inr(f7)} for a 7-seater (₹{R5} / ₹{R7} per km, {MIN_KM} km minimum billing). A round trip of about {round_km} km is about {inr(rt5)} / {inr(rt7)}. Tolls and parking are extra.')),
        (f'How long does the drive take?', f'About {r["time"]} for roughly {km} km via {r["via"]}, depending on traffic, weather and stops.'),
        ('Are tolls included?', 'No. Tolls and parking are paid separately as actuals. Fuel, AC and the driver are included in the per-km fare.'),
        ('Can I book for early morning or late night?', 'Yes, we run 24×7. Early starts are the best way to avoid traffic and temple queues.'),
    ]
    notes = ''.join(f'<li>{n}</li>' for n in r['notes'])
    form = L.quick_form(f'Book {heading}', 'Pre-filled for your trip', (['Round Trip', 'One-Way Outstation'] if is_tour else ['One-Way Outstation', 'Round Trip']), 'Pune', name)
    form = form.replace('placeholder="Include return distance for round trips">', f'value="{km}" placeholder="Include return distance for round trips">')
    body = L.hero(
        f'{ic(r["icon"])} Pune → {name} · ₹{R5}/km (5-seater) / ₹{R7}/km (7-seater)',
        f'{heading.replace(" Cab", "")} <span class="hl">Cab Service</span>' if not is_tour else f'Ashtavinayak Darshan <span class="hl">by Car from Pune</span>',
        f'Comfortable, verified cabs from Pune to {name} via {r["via"]}. Flat per-km pricing, clean AC cars and drivers who know the route.',
        [(f'~{km} km', 'Distance' if not is_tour else 'Circuit'), (r['time'], 'Travel time'), (f'₹{R5} / ₹{R7}', '5 / 7-seater per km'),
         ((f'{inr(rt5)} / {inr(rt7)}') if is_tour else f'{inr(f5)} / {inr(f7)}', 'Estimated fare' if is_tour else 'One-way fare')],
        f'WhatsApp for {name}', f'Hi Baste Travels, I want a cab from Pune to {name}', form,
    ) + L.article(f'''
<h2>Pune to {name}: what to know</h2>
<p>{r["why"]}</p>
<ul>{notes}</ul>
<h2>Fare</h2>
''' + L.table(['Trip', '5-seater', '7-seater'], fare_rows, f'₹{R5}/km (5-seater) / ₹{R7}/km (7-seater). Distances are approximate; you pay for the actual kilometres. Tolls and parking extra.') + f'''
<p><strong>Route:</strong> via {r["via"]}. <strong>Good stops:</strong> {r["stops"]}.</p>
<div class="highlight-box"><p>Food and stay for the driver on overnight trips are agreed at booking. Every trip comes with a police-verified driver, a clean AC car and live location sharing on request.</p></div>
''') + L.faq(faqs) + L.related([
        ('/routes.html', 'All routes', 'Fares across Maharashtra'),
        ('/outstation-cab-service-pune/', 'Outstation Cabs', f'₹{R5}/km (5-seater) / ₹{R7}/km (7-seater)'),
        ('/fleet/', 'Our Fleet', 'Sedan, SUV, Tempo Traveller'),
        ('/booking.html', 'Book a cab', 'Get a quote in minutes'),
    ]) + L.cta(f'Planning a trip to {name}?', 'Call or WhatsApp now and we confirm the car, driver and fare in minutes.', f'Hi Baste Travels, I want a cab from Pune to {name}')
    ld = [{"@context": "https://schema.org", "@type": "Service", "name": heading, "serviceType": "Outstation taxi", "url": url,
           "description": html.unescape(desc), "provider": {"@id": BIZ},
           "areaServed": [{"@type": "City", "name": "Pune"}, {"@type": "Place", "name": name}, {"@type": "State", "name": "Maharashtra"}],
           "offers": [{"@type": "Offer", "name": n, "priceCurrency": "INR", "url": url,
                       "priceSpecification": {"@type": "UnitPriceSpecification", "price": str(p), "priceCurrency": "INR", "unitText": "per km"}}
                      for n, p in (('5-seater outstation fare', R5), ('7-seater outstation fare', R7))]}, faq_ld(faqs)]
    render(url, title, desc, [('Home', f'{SITE}/'), ('Routes', f'{SITE}/routes.html'), (heading.replace(' Cab', ''), url)], body, ld,
           ROOT / f"pune-to-{r['slug']}-cab.html", active='routes')
    return url, heading


def build():
    built = [area_page(a) for a in AREAS] + [route_page(r) for r in ROUTES]
    for url, kw in built:
        print('built', url.replace(SITE, ''), f'({kw})')
    return built


if __name__ == '__main__':
    build()
