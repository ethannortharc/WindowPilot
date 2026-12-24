import Foundation

// MARK: - TabTopic

/// What kind of site an address is, judged from the address alone: no network,
/// no look at the page. The no-AI fallback for grouping, and the source of the
/// "never show these to a model" default (mail and finance). No list knows every
/// bank, so that default leans towards hiding too much, and the user can add to it.
public enum TabTopic: String, CaseIterable {
    case work, dev, ai, mail, shopping, media, social, reading, finance, travel

    public var name: String {
        switch self {
        case .work: return "Work"
        case .dev: return "Development"
        case .ai: return "AI"
        case .mail: return "Mail"
        case .shopping: return "Shopping"
        case .media: return "Video & Music"
        case .social: return "Social"
        case .reading: return "Reading"
        case .finance: return "Finance"
        case .travel: return "Travel"
        }
    }

    /// Topics a model never sees unless the user removes the protection:
    /// their page titles carry balances, senders and subjects.
    public static let sensitive: Set<TabTopic> = [.mail, .finance]

    /// The topic of an address, or nil when the table has no answer.
    /// The longest match wins, so `mail.google.com` is mail while
    /// `google.com` on its own is nothing in particular.
    public static func of(_ address: TabAddress) -> TabTopic? {
        if address.scheme.hasPrefix("chrome") {
            return ["extensions", "inspect"].contains(address.host) ? .dev : nil
        }
        guard address.isWeb else { return nil }
        if let topic = sensitiveTopic(of: address) { return topic }
        if isLocal(address.host) { return .dev }
        return listed(address) { _ in true } ?? byFirstLabel[address.domain.split(separator: ".").first.map(String.init) ?? ""]
    }

    /// Mail and money, checked before anything else: `mail.notion.so` is mail
    /// although the rest of notion.so is work.
    private static func sensitiveTopic(of address: TabAddress) -> TabTopic? {
        let labels = address.domain.split(separator: ".").map(String.init)
        let segment = address.path.split(separator: "/").first.map { $0.lowercased() } ?? ""
        if labels.contains(where: { ($0.hasPrefix("mail") || $0.hasSuffix("mail") || $0 == "owa") && $0 != "dailymail" })
            || ["mail", "webmail", "owa"].contains(segment) { return .mail }
        if labels.contains(where: { $0.contains("bank") || $0.contains("creditunion") || $0.hasSuffix("fcu") || bankNames.contains($0) }) {
            return .finance
        }
        return listed(address, where: sensitive.contains)
    }

    /// The table's answer for the longest matching domain whose topic `accepts`.
    private static func listed(_ address: TabAddress, where accepts: (TabTopic) -> Bool) -> TabTopic? {
        let segment = address.path.split(separator: "/").first.map { "/\($0)" } ?? ""
        var labels = address.domain.split(separator: ".").map(String.init)
        while labels.count >= 2 {
            let domain = labels.joined(separator: ".")
            if let hit = table[domain + segment] ?? table[domain], accepts(hit) { return hit }
            labels.removeFirst()
        }
        return nil
    }

    /// True for exactly the domains in the table. Subdomains do not count:
    /// anyone can have one under github.io.
    public static func isWellKnown(domain: String) -> Bool {
        table[domain] != nil || ["google.com", "bing.com", "duckduckgo.com", "baidu.com"].contains(domain)
    }

    /// Banks that use the same name under many countries' domains.
    private static let bankNames: Set<String> = [
        "hsbc", "barclays", "santander", "bbva", "ing", "bnpparibas", "societegenerale", "unicredit", "ubs",
        "citi", "chase", "jpmorgan", "morganstanley", "goldmansachs", "revolut", "monzo", "n26", "lloyds", "natwest",
        "dbs", "ocbc", "uob", "hangseng", "bochk", "hkbea", "anz", "westpac", "nab", "commbank", "icbc", "ccb", "boc",
        "abchina", "cmbchina", "paypal", "wise", "binance", "schwab", "fidelity", "vanguard", "interactivebrokers",
    ]

    private static func isLocal(_ host: String) -> Bool {
        let name = host.split(separator: ":").first.map(String.init) ?? host
        return name == "localhost" || name.hasSuffix(".local") || name.hasSuffix(".test")
            || name.hasPrefix("127.") || name.hasPrefix("192.168.") || name.hasPrefix("10.")
    }

    private static let byFirstLabel: [String: TabTopic] = [
        "docs": .dev, "developer": .dev, "developers": .dev, "api": .dev, "dev": .dev, "git": .dev,
        "gitlab": .dev, "ci": .dev, "console": .dev, "staging": .dev, "grafana": .dev,
        "mail": .mail, "webmail": .mail, "email": .mail,
        "shop": .shopping, "store": .shopping,
        "blog": .reading, "news": .reading,
        "calendar": .work, "wiki": .work, "jira": .work, "confluence": .work,
    ]

    private static let table: [String: TabTopic] = {
        var table: [String: TabTopic] = [:]
        for (topic, sites) in sites {
            for site in sites.split(whereSeparator: \.isWhitespace) { table[String(site)] = topic }
        }
        return table
    }()

    /// A domain covers its subdomains; `domain/segment` covers that first path segment.
    private static let sites: [(TabTopic, String)] = [
        (.work, """
            docs.google.com sheets.google.com slides.google.com drive.google.com calendar.google.com meet.google.com
            forms.google.com sites.google.com keep.google.com workspace.google.com chat.google.com
            office.com sharepoint.com onedrive.live.com teams.microsoft.com teams.live.com
            notion.so notion.com notion.site slack.com zoom.us zoom.com webex.com figma.com canva.com miro.com
            trello.com asana.com monday.com clickup.com airtable.com linear.app atlassian.net atlassian.com
            basecamp.com dropbox.com box.com evernote.com coda.io loom.com calendly.com docusign.com
            feishu.cn larksuite.com larkoffice.com dingtalk.com yuque.com shimo.im docs.qq.com meeting.tencent.com
            work.weixin.qq.com kdocs.cn wps.cn wps.com processon.com teambition.com tapd.cn
            salesforce.com hubspot.com workday.com greenhouse.io lever.co bamboohr.com gusto.com
            """),
        (.dev, """
            github.com github.io githubusercontent.com gitlab.com bitbucket.org gitee.com codeberg.org sourcehut.org
            stackoverflow.com stackexchange.com serverfault.com superuser.com askubuntu.com
            npmjs.com pypi.org crates.io docs.rs pkg.go.dev go.dev rubygems.org packagist.org nuget.org mvnrepository.com
            developer.mozilla.org developer.chrome.com developer.apple.com developer.android.com developers.google.com
            developers.cloudflare.com web.dev caniuse.com learn.microsoft.com
            rust-lang.org python.org nodejs.org typescriptlang.org react.dev vuejs.org svelte.dev angular.dev nextjs.org
            tailwindcss.com vite.dev bun.sh deno.com swift.org kotlinlang.org postgresql.org sqlite.org redis.io
            mongodb.com mysql.com docker.com kubernetes.io nginx.org apache.org playwright.dev
            vercel.com netlify.com cloudflare.com heroku.com render.com fly.io railway.app supabase.com
            firebase.google.com console.cloud.google.com cloud.google.com aws.amazon.com console.aws.amazon.com
            portal.azure.com azure.microsoft.com digitalocean.com linode.com vultr.com aliyun.com cloud.tencent.com
            sentry.io grafana.com datadoghq.com codepen.io codesandbox.io stackblitz.com replit.com jsfiddle.net
            leetcode.com leetcode.cn hackerrank.com kaggle.com huggingface.co readthedocs.io gitbook.io
            news.ycombinator.com dev.to hashnode.com lobste.rs juejin.cn csdn.net cnblogs.com segmentfault.com
            v2ex.com oschina.net infoq.cn infoq.com tailscale.com cursor.com jetbrains.com
            platform.openai.com platform.claude.com console.anthropic.com docs.anthropic.com docs.claude.com
            ai.google.dev openrouter.ai appstoreconnect.apple.com testflight.apple.com
            chromewebstore.google.com/devconsole postman.com swagger.io regex101.com crontab.guru
            """),
        (.ai, """
            chatgpt.com chat.openai.com openai.com claude.ai claude.com anthropic.com gemini.google.com
            aistudio.google.com notebooklm.google.com labs.google copilot.microsoft.com perplexity.ai poe.com
            grok.com x.ai meta.ai chat.mistral.ai mistral.ai deepseek.com kimi.com kimi.moonshot.cn moonshot.cn
            doubao.com yuanbao.tencent.com tongyi.com tongyi.aliyun.com qianwen.com yiyan.baidu.com chatglm.cn
            midjourney.com sora.com runwayml.com elevenlabs.io suno.com character.ai you.com phind.com manus.im
            lovable.dev bolt.new v0.dev v0.app pi.ai genspark.ai monica.im cohere.com replicate.com
            """),
        (.mail, """
            mail.google.com outlook.live.com outlook.office.com outlook.office365.com outlook.com hotmail.com
            mail.yahoo.com mail.proton.me proton.me fastmail.com mail.zoho.com icloud.com/mail mail.aol.com
            mail.qq.com exmail.qq.com mail.163.com mail.126.com mail.sina.com.cn mail.aliyun.com hey.com
            superhuman.com outlook.cloud.microsoft qiye.aliyun.com qiye.163.com tuta.com tutanota.com
            mailbox.org zoho.com/mail gmx.com gmx.net gmx.de web.de posteo.de runbox.com missiveapp.com
            frontapp.com front.com shortwave.com spikenow.com messagingengine.com
            """),
        (.shopping, """
            amazon.com amazon.cn amazon.co.jp amazon.co.uk amazon.de amazon.ca amazon.fr amazon.com.au
            ebay.com walmart.com target.com costco.com bestbuy.com etsy.com aliexpress.com alibaba.com 1688.com
            taobao.com tmall.com jd.com pinduoduo.com yangkeduo.com temu.com shein.com rakuten.com vip.com
            suning.com dangdang.com goofish.com smzdm.com dewu.com meituan.com ele.me dianping.com
            sephora.com ulta.com dermstore.com nordstrom.com macys.com kohls.com gap.com zara.com hm.com
            uniqlo.com nike.com adidas.com lululemon.com patagonia.com rei.com zappos.com
            homedepot.com lowes.com ikea.com wayfair.com newegg.com bhphotovideo.com apple.com/shop
            store.google.com instacart.com doordash.com ubereats.com grubhub.com wholefoodsmarket.com
            safeway.com samsclub.com chewy.com sayweee.com yamibuy.com iherb.com slickdeals.net
            camelcamelcamel.com woot.com shop.app cvs.com walgreens.com
            """),
        (.media, """
            youtube.com youtu.be bilibili.com netflix.com twitch.tv vimeo.com hulu.com disneyplus.com max.com
            primevideo.com tv.apple.com peacocktv.com paramountplus.com crunchyroll.com plex.tv
            iqiyi.com v.qq.com youku.com mgtv.com douyin.com tiktok.com kuaishou.com ixigua.com
            spotify.com music.apple.com podcasts.apple.com music.163.com y.qq.com soundcloud.com pandora.com
            ximalaya.com bandcamp.com imdb.com
            """),
        (.social, """
            x.com twitter.com facebook.com instagram.com threads.net threads.com linkedin.com reddit.com
            weibo.com xiaohongshu.com douban.com zhihu.com tieba.baidu.com discord.com web.telegram.org
            web.whatsapp.com wx.qq.com web.wechat.com messenger.com snapchat.com pinterest.com tumblr.com
            mastodon.social bsky.app quora.com nextdoor.com
            """),
        (.reading, """
            mp.weixin.qq.com medium.com substack.com nytimes.com bbc.com bbc.co.uk cnn.com reuters.com
            theguardian.com washingtonpost.com economist.com apnews.com npr.org theatlantic.com newyorker.com
            vox.com axios.com politico.com forbes.com businessinsider.com theverge.com techcrunch.com wired.com
            arstechnica.com engadget.com 36kr.com huxiu.com sspai.com ifanr.com ithome.com thepaper.cn
            caixin.com sina.com.cn news.qq.com news.163.com sohu.com toutiao.com people.com.cn xinhuanet.com
            wikipedia.org baike.baidu.com zhuanlan.zhihu.com jianshu.com news.google.com feedly.com
            inoreader.com readwise.io getpocket.com arxiv.org scholar.google.com nature.com sciencedirect.com
            goodreads.com weread.qq.com
            """),
        (.finance, """
            robinhood.com tradingview.com finance.yahoo.com google.com/finance schwab.com fidelity.com
            vanguard.com etrade.com interactivebrokers.com webull.com futunn.com moomoo.com tigerbrokers.com
            xueqiu.com eastmoney.com 10jqka.com.cn cnbc.com marketwatch.com seekingalpha.com investing.com
            bloomberg.com ft.com wsj.com barrons.com finviz.com stockanalysis.com morningstar.com barchart.com
            coinbase.com binance.com okx.com kraken.com coinmarketcap.com coingecko.com
            chase.com bankofamerica.com wellsfargo.com citi.com capitalone.com americanexpress.com discover.com
            paypal.com wise.com venmo.com creditkarma.com turbotax.intuit.com irs.gov treasurydirect.gov sec.gov
            fred.stlouisfed.org alipay.com cmbchina.com icbc.com.cn
            pnc.com truist.com ally.com td.com key.com regions.com mtb.com bmo.com rbc.com rbcroyalbank.com
            cibc.com scotiaonline.com huntington.com 53.com marcus.com synchrony.com navyfederal.org penfed.org
            usaa.com sofi.com chime.com current.com varomoney.com cash.app zellepay.com affirm.com klarna.com
            afterpay.com wealthfront.com betterment.com acorns.com stash.com public.com m1.com tastytrade.com
            thinkorswim.com merrilledge.com ml.com tdameritrade.com troweprice.com tiaa.org principal.com
            empower.com netbenefits.com quicken.com ynab.com monarchmoney.com monarch.com copilot.money
            rocketmoney.com intuit.com hrblock.com freetaxusa.com dashboard.stripe.com checkout.stripe.com
            billing.stripe.com invoice.stripe.com connect.stripe.com brex.com ramp.com mercury.com
            squareup.com experian.com equifax.com transunion.com annualcreditreport.com carta.com
            gemini.com crypto.com bybit.com kucoin.com bitstamp.net gate.io gate.com metamask.io ledger.com
            longbridge.com longbridgeapp.com futuhk.com itiger.com za.group ccb.com boc.cn abchina.com
            abchina.com.cn spdb.com.cn cib.com.cn cmbc.com.cn hxb.com.cn pingan.com psbc.com unionpay.com 95516.com
            tenpay.com pay.weixin.qq.com lu.com antfortune.com htsc.com.cn citics.com gtja.com guosen.com.cn
            gf.com.cn cmschina.com chinatax.gov.cn
            """),
        (.travel, """
            google.com/maps maps.google.com google.com/travel google.com/flights maps.apple.com amap.com
            map.baidu.com booking.com airbnb.com expedia.com kayak.com skyscanner.com trip.com ctrip.com
            qunar.com fliggy.com 12306.cn united.com delta.com aa.com southwest.com alaskaair.com jetblue.com
            hotels.com marriott.com hilton.com hyatt.com ihg.com tripadvisor.com uber.com lyft.com yelp.com
            opentable.com turo.com hertz.com enterprise.com amtrak.com flightaware.com recreation.gov
            """),
    ]
}
