import Foundation

/// Language-specific vocabulary and address conventions for `CardParser`.
///
/// Every non-English table is the English base plus a language delta — real
/// cards mix languages freely ("CEO", "Ltd", ASCII emails appear everywhere).
///
/// All keyword entries are stored PRE-FOLDED: lowercase, diacritics stripped,
/// Turkish dotless ı replaced with i ("Straße" → "strasse", "Müdür" → "mudur",
/// Cyrillic "й" → "и"). `CardParser.foldedForMatch` applies the same folding to
/// card lines before comparison, so one entry matches every printed variant.
nonisolated struct CardTerms: Sendable {
    let titleKeywords: [String]
    let corpKeywords: [String]
    let streetKeywords: [String]
    let nameBadKeywords: [String]
    let honorifics: Set<String>
    /// Matched word-bounded against the folded line ("fax", "faks", "факс").
    let faxLabels: [String]
    let mobileLabels: [String]
    /// Words that introduce a phone extension ("ext", "доб", "dahili").
    let extensionLabels: [String]
    /// Extra postal-code regexes beyond the shared 5-digit rule.
    let postalPatterns: [String]
    /// Availability phrases ("SERVICE 24/7", "7/24", "rund um die Uhr"), matched
    /// as regexes against the raw line like `postalPatterns`, not folded.
    let availabilityPatterns: [String]
    /// Folded prefixes of a specialty line ("Specializing in…"). A prefix, so
    /// one entry covers every inflection ("specializ" → -ing, -ed, -es).
    let specialtyPrefixes: [String]
    /// "123 Main St" (true) vs "Musterstraße 12" (false).
    let streetNumberLeading: Bool
    /// Whether ", VA"-style state abbreviations mark an address line.
    let usesStateAbbreviations: Bool
    /// TLDs added to the website regex beyond the English base list.
    let extraTLDs: [String]
    /// Chinese-style text: no spaces between words, so keywords containing CJK
    /// characters match as substrings, and person names are 2–4 characters
    /// split family-name-first instead of on whitespace.
    let usesCJKConventions: Bool

    static func terms(for language: CardLanguage) -> CardTerms {
        switch language {
        case .en: return en
        case .de: return de
        case .es: return es
        case .fr: return fr
        case .ru: return ru
        case .uk: return uk
        case .tr: return tr
        case .pt: return pt
        case .ar: return ar
        case .zh: return zh
        }
    }

    /// Returns a copy with the delta appended (and locale flags replaced).
    private func adding(
        titles: [String] = [],
        corps: [String] = [],
        streets: [String] = [],
        badNames: [String] = [],
        honorifics extraHonorifics: Set<String> = [],
        fax: [String] = [],
        mobile: [String] = [],
        ext: [String] = [],
        postal: [String] = [],
        availability: [String] = [],
        specialty: [String] = [],
        streetNumberLeading: Bool = false,
        tlds: [String] = [],
        cjk: Bool = false
    ) -> CardTerms {
        CardTerms(
            titleKeywords: titleKeywords + titles,
            corpKeywords: corpKeywords + corps,
            streetKeywords: streetKeywords + streets,
            nameBadKeywords: nameBadKeywords + badNames,
            honorifics: honorifics.union(extraHonorifics),
            faxLabels: faxLabels + fax,
            mobileLabels: mobileLabels + mobile,
            extensionLabels: extensionLabels + ext,
            postalPatterns: postalPatterns + postal,
            availabilityPatterns: availabilityPatterns + availability,
            specialtyPrefixes: specialtyPrefixes + specialty,
            streetNumberLeading: streetNumberLeading,
            usesStateAbbreviations: false,
            extraTLDs: extraTLDs + tlds,
            usesCJKConventions: cjk
        )
    }

    // MARK: - English base (the pre-existing CardParser tables)

    static let en = CardTerms(
        titleKeywords: [
            "ceo", "cto", "cfo", "coo", "cmo", "founder", "co founder", "cofounder",
            "president", "vp", "vice president", "director", "manager", "engineer",
            "developer", "designer", "consultant", "owner", "partner", "head of",
            "lead", "principal", "architect", "specialist", "analyst", "officer",
            "chief", "associate", "executive", "realtor", "agent", "broker",
            "attorney", "esq", "counsel", "lawyer", "paralegal", "sales",
            "salesperson", "salesman", "saleswoman",
            "representative", "advisor", "adviser", "producer", "coordinator",
            "supervisor", "assistant", "accountant", "cpa", "notary", "coach",
            "therapist", "stylist", "photographer", "contractor", "electrician",
            "plumber", "inspector", "appraiser", "loan officer", "underwriter",
            "recruiter", "strategist", "instructor", "trainer", "esthetician",
            "technician"
        ],
        corpKeywords: [
            "inc", "llc", "llp", "ltd", "corp", "corporation", "group", "company",
            "studio", "studios", "agency", "labs", "technologies", "tech",
            "solutions", "consulting", "partners", "holdings", "realty",
            "properties", "salon", "spa", "restaurant", "cafe", "clinic", "dental",
            "medical", "insurance", "financial", "capital", "ventures",
            "enterprises", "services", "associates", "brokerage", "builders",
            "construction", "firm", "bank", "title", "escrow", "mortgage"
        ],
        streetKeywords: [
            "street", "st", "avenue", "ave", "road", "rd", "boulevard", "blvd",
            "drive", "dr", "lane", "ln", "suite", "ste", "floor", "fl", "unit",
            "highway", "hwy", "parkway", "pkwy", "court", "ct", "place", "pl",
            "plaza", "way", "circle", "cir", "terrace", "trail", "box"
        ],
        nameBadKeywords: [
            "inc", "llc", "ltd", "corp", "company", "group", "studio", "agency",
            "labs", "technologies", "solutions", "consulting", "street", "avenue",
            "road", "suite", "floor", "building", "@", "www", "http", ".com",
            "salon", "spa", "restaurant", "realty", "insurance", "law",
            // Trade lines an electrician's or contractor's card sets in the
            // shape of a name ("Fire Alarm", "High voltage").
            "voltage", "alarm"
        ],
        honorifics: ["dr", "mr", "mrs", "ms", "prof"],
        faxLabels: ["fax", "telefax"],
        mobileLabels: ["mobile", "cell", "cellphone"],
        extensionLabels: ["ext", "extension"],
        postalPatterns: [],
        availabilityPatterns: [
            #"\b24\s*/\s*7\b"#,
            #"(?i)\b24\s*(hrs?|hours)\b"#,
            #"(?i)\b7\s*days\s*a\s*week\b"#,
            #"(?i)\bby appointment\b"#,
        ],
        // Not "specialty": "Specialty Coffee Roasters" is a company name.
        specialtyPrefixes: ["specializ", "specialis"],
        streetNumberLeading: true,
        usesStateAbbreviations: true,
        extraTLDs: [],
        usesCJKConventions: false
    )

    // MARK: - Language deltas

    static let de = en.adding(
        titles: [
            "geschaftsfuhrer", "geschaftsfuhrerin", "inhaber", "inhaberin",
            "leiter", "leiterin", "leitung", "vorstand", "prokurist", "berater",
            "beraterin", "entwickler", "vertrieb", "verkauf", "rechtsanwalt",
            "rechtsanwaltin", "steuerberater", "meister", "immobilienmakler"
        ],
        corps: [
            "gmbh", "ag", "kg", "ohg", "ug", "mbh", "co kg", "stiftung", "verein",
            "kanzlei", "werkstatt", "versicherung", "immobilien", "beratung",
            "handwerk", "bau"
        ],
        streets: [
            "strasse", "str", "weg", "platz", "allee", "gasse", "ring", "damm",
            "ufer", "etage", "stock", "postfach", "haus"
        ],
        badNames: ["gmbh", "strasse", "kanzlei", "immobilien"],
        honorifics: ["herr", "frau", "dipl"],
        mobile: ["mobil", "handy"],
        ext: ["durchwahl", "dw"],
        availability: [#"(?i)\brund um die uhr\b"#, #"(?i)\b24\s*std\b"#],
        specialty: ["spezialisiert", "spezialgebiet"],
        tlds: ["at", "ch", "eu"]
    )

    static let es = en.adding(
        titles: [
            "director", "directora", "gerente", "abogado", "abogada", "ingeniero",
            "ingeniera", "consultor", "consultora", "disenador", "disenadora",
            "ventas", "contador", "contadora", "arquitecto", "arquitecta",
            "medico", "medica", "dentista", "asesor", "asesora", "fundador",
            "fundadora", "socio", "socia"
        ],
        corps: [
            "s l", "sl", "s a", "sa", "slu", "srl", "cia", "compania", "grupo",
            "despacho", "bufete", "inmobiliaria", "consultoria", "asesoria",
            "seguros", "clinica", "taller"
        ],
        streets: [
            "calle", "avda", "avenida", "paseo", "carretera", "camino", "piso",
            "planta", "oficina", "local", "apartado", "poligono", "edificio"
        ],
        badNames: ["inmobiliaria", "seguros", "bufete"],
        honorifics: ["sr", "sra", "srta", "don", "dona", "lic"],
        mobile: ["movil"],
        availability: [#"(?i)\b24\s*horas\b"#, #"(?i)\blas\s*24\s*h\b"#],
        specialty: ["especializad", "especialistas en", "nos especializamos"],
        tlds: ["es", "mx", "ar", "cl", "eu"]
    )

    static let fr = en.adding(
        titles: [
            "directeur", "directrice", "gerant", "gerante", "fondateur",
            "fondatrice", "ingenieur", "ingenieure", "conseiller", "conseillere",
            "avocat", "avocate", "notaire", "expert comptable", "commercial",
            "commerciale", "responsable", "chef de", "developpeur", "developpeuse",
            "architecte", "artisan"
        ],
        corps: [
            "sarl", "sas", "sasu", "eurl", "sa", "sci", "et cie", "cabinet",
            "atelier", "immobilier", "assurances", "conseil", "agence", "societe"
        ],
        streets: [
            "rue", "chemin", "allee", "impasse", "quai", "cours", "batiment",
            "etage", "bp", "cedex", "zone", "za", "zi"
        ],
        badNames: ["sarl", "cabinet", "immobilier", "assurances"],
        honorifics: ["m", "mme", "mlle", "me"],
        mobile: ["portable"],
        ext: ["poste"],
        postal: [],
        availability: [#"(?i)\b24\s*h\s*/\s*24\b"#, #"(?i)\b7\s*j\s*/\s*7\b"#],
        // No specialty delta: folded "spécialisé" is "specialise", which the
        // English "specialis" prefix already covers.
        streetNumberLeading: true,
        tlds: ["be", "ch", "lu", "eu"]
    )

    static let ru = en.adding(
        titles: [
            "генеральныи директор", "директор", "руководитель", "менеджер",
            "инженер", "юрист", "адвокат", "бухгалтер", "консультант",
            "специалист", "начальник", "заместитель", "представитель", "риэлтор",
            "дизаинер", "разработчик", "основатель", "владелец", "управляющии",
            "архитектор", "врач", "нотариус"
        ],
        corps: [
            "ооо", "зао", "оао", "пао", "ип", "ао", "нко", "компания", "группа",
            "агентство", "студия", "банк", "страхование", "недвижимость",
            "клиника", "салон", "холдинг", "завод", "фирма"
        ],
        streets: [
            "ул", "улица", "пр", "проспект", "пер", "переулок", "наб",
            "набережная", "шоссе", "бульвар", "дом", "корпус", "стр", "строение",
            "офис", "оф", "этаж", "каб", "пл", "площадь", "мкр"
        ],
        badNames: ["ооо", "компания", "агентство", "банк"],
        honorifics: ["г-н", "г-жа"],
        fax: ["факс"],
        mobile: ["моб", "мобильныи", "сотовыи"],
        ext: ["доб", "внутр"],
        postal: [#"\b\d{6}\b"#],
        availability: [#"(?i)круглосуточно"#, #"(?i)без выходных"#],
        specialty: ["специализ"],
        tlds: ["ru", "su"]
    )

    static let uk = en.adding(
        titles: [
            "генеральнии директор", "директор", "керівник", "менеджер", "інженер",
            "юрист", "адвокат", "бухгалтер", "консультант", "спеціаліст",
            "фахівець", "засновник", "власник", "розробник", "дизаинер",
            "архітектор", "лікар", "нотаріус"
        ],
        corps: [
            "тов", "фоп", "пп", "прат", "ват", "компанія", "група", "агентство",
            "студія", "банк", "страхування", "нерухомість", "клініка", "фірма"
        ],
        streets: [
            "вул", "вулиця", "просп", "проспект", "пров", "провулок", "наб",
            "шосе", "бульвар", "буд", "будинок", "корп", "офіс", "оф", "поверх",
            "пл", "площа"
        ],
        badNames: ["тов", "компанія", "агентство", "банк"],
        honorifics: ["пан", "пані"],
        fax: ["факс"],
        mobile: ["моб", "мобільнии"],
        ext: ["дод", "внутр"],
        availability: [#"(?i)цілодобово"#, #"(?i)без вихідних"#],
        specialty: ["спеціаліз"],
        tlds: ["ua"]
    )

    static let tr = en.adding(
        titles: [
            "genel mudur", "mudur", "muduru", "kurucu", "ortak", "yonetici",
            "direktor", "muhendis", "mimar", "avukat", "doktor", "danisman",
            "uzman", "satis", "pazarlama", "temsilci", "muhasebeci", "emlakci",
            "gelistirici", "tasarimci"
        ],
        corps: [
            "a s", "ltd sti", "sti", "tic", "san", "holding", "sirketi", "sirket",
            "grup", "ajans", "danismanlik", "insaat", "emlak", "sigorta",
            "hukuk burosu", "muhendislik"
        ],
        streets: [
            "cad", "caddesi", "cadde", "sok", "sokak", "sokagi", "mah", "mahalle",
            "mahallesi", "bulvari", "blv", "no", "kat", "daire", "apt",
            "is merkezi", "osb"
        ],
        badNames: ["sirket", "insaat", "sigorta", "emlak"],
        honorifics: ["bay", "bayan", "av", "doc"],
        fax: ["faks"],
        mobile: ["cep", "gsm"],
        ext: ["dahili"],
        // "7/24" is the Turkish word order; the patterns run on the raw line,
        // so they spell the diacritics out rather than relying on folding.
        availability: [
            #"\b7\s*/\s*24\b"#,
            #"(?i)\b24\s*saat\b"#,
            #"(?i)\b7\s*g[uü]n\b"#,
        ],
        specialty: ["uzmanlik alan", "uzmanlik"],
        tlds: ["tr"]
    )

    static let pt = en.adding(
        titles: [
            "diretor", "diretora", "gerente", "socio", "socia", "fundador",
            "fundadora", "engenheiro", "engenheira", "advogado", "advogada",
            "arquiteto", "arquiteta", "consultor", "consultora", "contador",
            "contadora", "contabilista", "vendas", "comercial", "desenvolvedor",
            "desenvolvedora"
        ],
        corps: [
            "lda", "ltda", "s a", "sa", "unipessoal", "cia", "companhia", "grupo",
            "escritorio", "imobiliaria", "consultoria", "advocacia", "construtora",
            "seguros", "clinica"
        ],
        streets: [
            "rua", "avenida", "av", "travessa", "praca", "largo", "estrada",
            "alameda", "andar", "sala", "loja", "apartado", "bairro"
        ],
        badNames: ["lda", "imobiliaria", "seguros"],
        honorifics: ["sr", "sra", "dra", "eng", "arq"],
        mobile: ["telemovel", "celular"],
        ext: ["ramal"],
        postal: [#"\b\d{4}-\d{3}\b"#],
        availability: [#"(?i)\b24\s*horas\b"#],
        specialty: ["especializad", "especialistas em"],
        tlds: ["pt", "br", "eu"]
    )

    /// Arabic entries are stored pre-folded like everything else: hamza seats
    /// decompose under diacritic folding (أ→ا, ؤ→و, ئ→ي), so keywords use the
    /// bare letters — `foldedForMatch` normalizes card text the same way.
    static let ar = en.adding(
        titles: [
            "مدير", "المدير", "مدير عام", "المدير العام", "رييس", "الرييس",
            "مدير تنفيذي", "موسس", "شريك", "مهندس", "محامي", "مستشار", "محاسب",
            "مبيعات", "تسويق", "وكيل", "سمسار", "طبيب", "صيدلي", "مقاول"
        ],
        corps: [
            "شركة", "موسسة", "مجموعة", "ش م م", "ذ م م", "مكتب", "وكالة",
            "مصنع", "تجارة", "مقاولات", "عقارات", "تامين", "استشارات", "مصرف"
        ],
        streets: [
            "شارع", "طريق", "حي", "منطقة", "مبنى", "برج", "دور", "طابق",
            "ص ب", "صندوق بريد", "مجمع", "ميدان"
        ],
        badNames: ["شركة", "موسسة", "شارع", "عقارات"],
        honorifics: ["د", "م", "دكتور", "مهندس", "استاذ", "الاستاذ"],
        fax: ["فاكس"],
        mobile: ["جوال", "موبايل", "خلوي"],
        ext: ["تحويلة"],
        availability: [#"\b24\s*ساعة"#, #"طوال ايام الاسبوع"#],
        specialty: ["متخصص", "متخصصون"],
        tlds: ["sa", "ae", "eg", "qa", "kw", "bh", "om", "jo", "ma"]
    )

    /// One table covers Simplified and Traditional — cards print either.
    static let zh = en.adding(
        titles: [
            "总经理", "總經理", "董事长", "董事長", "董事", "经理", "經理",
            "副总", "副總", "总监", "總監", "主任", "工程师", "工程師",
            "设计师", "設計師", "顾问", "顧問", "律师", "律師", "会计师",
            "會計師", "销售", "銷售", "市场", "市場", "创始人", "創始人",
            "合伙人", "合夥人", "建筑师", "建築師", "医生", "醫生"
        ],
        corps: [
            "有限公司", "股份有限公司", "公司", "集团", "集團", "企业", "企業",
            "工作室", "事务所", "事務所", "科技", "贸易", "貿易", "实业",
            "實業", "银行", "銀行", "保险", "保險", "地产", "地產"
        ],
        streets: [
            "路", "街", "道", "号", "號", "室", "楼", "樓", "层", "層",
            "区", "區", "市", "省", "县", "縣", "镇", "鎮", "大厦", "大廈",
            "广场", "廣場", "工业园", "工業園", "弄", "巷"
        ],
        badNames: ["公司", "有限", "集团", "集團", "大厦", "大廈", "银行", "銀行"],
        fax: ["传真", "傳真"],
        mobile: ["手机", "手機"],
        ext: ["分机", "分機"],
        postal: [#"\b\d{6}\b"#],
        availability: [#"24\s*小[时時]"#, #"全年无休"#, #"全年無休"#],
        specialty: ["专业从事", "專業從事", "专营", "專營"],
        tlds: ["cn", "tw", "hk"],
        cjk: true
    )
}
