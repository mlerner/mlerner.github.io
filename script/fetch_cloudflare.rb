#!/usr/bin/env ruby
# Fetches traffic analytics for the site from Cloudflare and writes a snapshot
# to _data/cloudflare.json, which /stats.html renders.
#
#   CLOUDFLARE_API_TOKEN=... ruby script/fetch_cloudflare.rb   (or: rake cloudflare)
#
# The token needs Zone > Zone > Read and Zone > Analytics > Read.
#
# Cloudflare keeps about a year of daily totals and about a month of detailed
# data. Days already in the snapshot are kept and the "all time" page counts
# only ever grow, so running this regularly (at least monthly, ideally daily)
# builds up a longer history than Cloudflare itself has.

require 'date'
require 'json'
require 'net/http'
require 'uri'

ZONE_NAME = ENV.fetch('CLOUDFLARE_ZONE', 'micahlerner.com')
OUTPUT = File.expand_path('../_data/cloudflare.json', __dir__)
API = 'https://api.cloudflare.com/client/v4'.freeze
TOKEN = ENV['CLOUDFLARE_API_TOKEN'].to_s
abort('Set CLOUDFLARE_API_TOKEN') if TOKEN.empty?

YEAR_DAYS = 364   # how far back daily totals go
DETAIL_DAYS = 30  # how far back detailed (per page, per user agent) data goes

FEED_PATHS = %w[/feed.xml /atom.xml /feed].freeze
POST_PATH = %r{\A/\d{4}/\d{2}/\d{2}/.+\.html\z}.freeze
# What Cloudflare calls the user agent families of ordinary browsers.
BROWSERS = %w[Chrome ChromeMobile ChromeMobileWebview Firefox FirefoxMobile Safari MobileSafari
              MobileSafariWebview Edge Opera OperaMobile SamsungInternet].freeze

FEED_READER = /rss|feed|reader|newsblur|inoreader|miniflux|netnewswire|reeder|subscribers|bazqux|
               nextcloud-news|ifttt|kingfisher|newsboat|liferea|akregator|unread|readwise|omnivore/xi.freeze
AI_ASSISTANT = /([A-Za-z]+)-User\b/.freeze
AI_NAMES = { 'ChatGPT' => 'ChatGPT', 'Claude' => 'Claude', 'Perplexity' => 'Perplexity',
             'MistralAI' => 'Mistral', 'Gemini' => 'Gemini' }.freeze
AI_CRAWLER = /gptbot|claudebot|anthropic|ccbot|bytespider|meta-external|meta-webindexer|amazonbot|
              perplexitybot|oai-searchbot|google-extended|applebot-extended|cohere|diffbot/xi.freeze
SCRIPT = /\A(curl|wget|python|go-http-client|java|node|axios|okhttp|ruby|libwww|aiohttp|httpx|
             scrapy|got|undici|php|guzzle|reqwest|headlesschrome)/xi.freeze

REFERRERS = {
  /(\A|\.)google\./ => 'Google', /news\.ycombinator\.com|hckrnews/ => 'Hacker News',
  /(\A|\.)bing\.com/ => 'Bing', /duckduckgo/ => 'DuckDuckGo', /kagi\.com/ => 'Kagi',
  /(\A|\.)(twitter|x)\.com|\At\.co\z/ => 'Twitter', /reddit\.com/ => 'Reddit',
  /linkedin\.com|lnkd\.in/ => 'LinkedIn', /github\.com/ => 'GitHub', /lobste\.rs/ => 'Lobsters',
  /chatgpt\.com|openai\.com/ => 'ChatGPT', /perplexity\.ai/ => 'Perplexity', /claude\.ai/ => 'Claude',
  /gemini\.google/ => 'Gemini', /brave\.com/ => 'Brave', /yandex\./ => 'Yandex', /baidu\.com/ => 'Baidu',
  /bsky\.app/ => 'Bluesky', /facebook\.com/ => 'Facebook', /substack\.com/ => 'Substack'
}.freeze

COUNTRIES = {
  'US' => 'United States', 'DE' => 'Germany', 'CN' => 'China', 'FR' => 'France',
  'SG' => 'Singapore', 'BE' => 'Belgium', 'NL' => 'Netherlands', 'CH' => 'Switzerland',
  'GB' => 'United Kingdom', 'IN' => 'India', 'CA' => 'Canada', 'JP' => 'Japan',
  'KR' => 'South Korea', 'BR' => 'Brazil', 'AU' => 'Australia', 'RU' => 'Russia',
  'HK' => 'Hong Kong', 'IE' => 'Ireland', 'SE' => 'Sweden', 'FI' => 'Finland',
  'ES' => 'Spain', 'IT' => 'Italy', 'PL' => 'Poland', 'TW' => 'Taiwan',
  'IL' => 'Israel', 'VN' => 'Vietnam', 'ID' => 'Indonesia', 'TR' => 'Turkey',
  'UA' => 'Ukraine', 'MX' => 'Mexico', 'AT' => 'Austria', 'DK' => 'Denmark',
  'NO' => 'Norway', 'CZ' => 'Czechia', 'PT' => 'Portugal', 'RO' => 'Romania',
  'AR' => 'Argentina', 'ZA' => 'South Africa', 'LT' => 'Lithuania', 'BG' => 'Bulgaria',
  'NZ' => 'New Zealand', 'GR' => 'Greece', 'HU' => 'Hungary', 'TH' => 'Thailand',
  'MY' => 'Malaysia', 'PH' => 'Philippines', 'PK' => 'Pakistan', 'BD' => 'Bangladesh',
  'EC' => 'Ecuador', 'VE' => 'Venezuela', 'PE' => 'Peru', 'SA' => 'Saudi Arabia', 'AE' => 'United Arab Emirates',
  'EG' => 'Egypt', 'NG' => 'Nigeria', 'CO' => 'Colombia', 'CL' => 'Chile', 'IR' => 'Iran'
}.freeze

CACHE_NAMES = {
  'hit' => 'Hit', 'miss' => 'Miss', 'revalidated' => 'Hit, after a recheck', 'expired' => 'Expired',
  'dynamic' => 'Not cached', 'none' => 'Not cacheable', 'stale' => 'Stale', 'bypass' => 'Bypassed',
  'updating' => 'Updating'
}.freeze

FILE_TYPES = {
  'html' => 'Pages', 'xml' => 'Feeds', 'rss' => 'Feeds', 'atom' => 'Feeds', 'pdf' => 'PDFs',
  'png' => 'Images', 'jpeg' => 'Images', 'jpg' => 'Images', 'gif' => 'Images', 'webp' => 'Images',
  'svg' => 'Images', 'ico' => 'Images', 'avif' => 'Images',
  'css' => 'CSS and JavaScript', 'js' => 'CSS and JavaScript',
  'woff' => 'Fonts', 'woff2' => 'Fonts', 'ttf' => 'Fonts', 'eot' => 'Fonts', 'otf' => 'Fonts'
}.freeze

def request(req)
  req['Authorization'] = "Bearer #{TOKEN}"
  uri = req.uri
  proxy = uri.find_proxy # honours HTTPS_PROXY, which Net::HTTP alone does not
  http = Net::HTTP.new(uri.host, uri.port, proxy&.host, proxy&.port, proxy&.user, proxy&.password)
  http.use_ssl = true
  http.read_timeout = 90
  body = nil
  5.times do |attempt|
    body = JSON.parse(http.request(req).body)
    break unless body['errors'].to_json =~ /rate limit/i

    sleep 15 * (attempt + 1)
  end
  errors = body['errors']
  abort("Cloudflare API error: #{errors.to_json}") if errors && !errors.empty?
  body
end

def zone_id
  uri = URI("#{API}/zones?name=#{URI.encode_www_form_component(ZONE_NAME)}")
  zone = request(Net::HTTP::Get.new(uri))['result'].first
  abort("No zone named #{ZONE_NAME} visible to this token") unless zone
  zone['id']
end

def graphql(zone, fields)
  req = Net::HTTP::Post.new(URI("#{API}/graphql"))
  req['Content-Type'] = 'application/json'
  query = "query($zone: String!) { viewer { zones(filter: {zoneTag: $zone}) { #{fields} } } }"
  req.body = { query: query, variables: { zone: zone } }.to_json
  request(req)['data']['viewer']['zones'].first
end

def list(values)
  "[#{values.map(&:to_json).join(', ')}]"
end

def share(part, whole)
  whole.zero? ? 0 : (part * 100.0 / whole).round(1)
end

# A short, readable name for a non-browser user agent.
def agent_name(user_agent)
  return 'No user agent' if user_agent.strip.empty?
  compatible = user_agent[/compatible;\s*([^;\/()]+?)\s*[\/;)]/, 1]
  return compatible if compatible && !compatible.start_with?('MSIE')
  return 'Incomplete browser user agent' if user_agent.start_with?('Mozilla/')

  user_agent[/\A[^\/\s(]+/] || user_agent[0, 30]
end

def agent_kind(user_agent)
  case user_agent
  when AI_ASSISTANT then 'AI assistant'
  when AI_CRAWLER then 'AI crawler'
  when SCRIPT then 'script'
  end
end

today = Date.today
last_day = today - 1
year_start = today - YEAR_DAYS
detail_start = today - DETAIL_DAYS
zone = zone_id

page_view = 'edgeResponseContentTypeName: "html", edgeResponseStatus: 200'
# A page view that looks like a person's: a current browser over HTTP/2 or 3.
human = %(#{page_view}, requestSource: "eyeball", userAgentBrowser_in: #{list(BROWSERS)}, ) +
        'clientRequestHTTPProtocol_in: ["HTTP/2", "HTTP/3"]'

data = graphql(zone, <<~GRAPHQL)
  daily: httpRequests1dGroups(limit: 400, filter: {date_geq: "#{year_start}", date_leq: "#{last_day}"}, orderBy: [date_ASC]) {
    dimensions { date } sum { requests pageViews bytes cachedRequests } uniq { uniques }
  }
  feedReaders: httpRequestsAdaptiveGroups(limit: 2000, filter: {date: "#{last_day}", clientRequestPath_in: #{list(FEED_PATHS)}}, orderBy: [count_DESC]) {
    count dimensions { userAgent }
  }
  speed: httpRequestsAdaptiveGroups(limit: 1, filter: {date_geq: "#{detail_start}", date_leq: "#{last_day}"}) {
    count quantiles { edgeTimeToFirstByteMsP50 edgeTimeToFirstByteMsP95 }
  }
GRAPHQL

# The detailed logs are sampled, and more coarsely the longer the period asked
# for: a month in one request comes back as one request in ten, multiplied back
# up, while a single day comes back whole. So the detail is fetched a day at a
# time and added up here.
def detail(zone, day, page_view, human)
  on = %(date: "#{day}")
  graphql(zone, <<~GRAPHQL)
    kinds: httpRequestsAdaptiveGroups(limit: 10000, filter: {#{on}, #{page_view}}) {
      count dimensions { date userAgentBrowser clientRequestHTTPProtocol }
    }
    feeds: httpRequestsAdaptiveGroups(limit: 100, filter: {#{on}, clientRequestPath_in: #{list(FEED_PATHS)}}) {
      count dimensions { date }
    }
    pages: httpRequestsAdaptiveGroups(limit: 10000, filter: {#{on}, #{human}}, orderBy: [count_DESC]) {
      count dimensions { date clientRequestPath }
    }
    referrers: httpRequestsAdaptiveGroups(limit: 2000, filter: {#{on}, #{human}, clientRefererHost_neq: ""}, orderBy: [count_DESC]) {
      count dimensions { clientRefererHost }
    }
    countries: httpRequestsAdaptiveGroups(limit: 250, filter: {#{on}, #{human}}, orderBy: [count_DESC]) {
      count dimensions { clientCountryName }
    }
    ai: httpRequestsAdaptiveGroups(limit: 2000, filter: {#{on}, userAgent_like: "%-User%"}, orderBy: [count_DESC]) {
      count dimensions { clientRequestPath userAgent }
    }
    agents: httpRequestsAdaptiveGroups(limit: 5000, filter: {#{on}, clientRequestPath_notin: #{list(FEED_PATHS)}}, orderBy: [count_DESC]) {
      count dimensions { userAgent userAgentBrowser }
    }
    cache: httpRequestsAdaptiveGroups(limit: 50, filter: {#{on}}, orderBy: [count_DESC]) {
      count dimensions { cacheStatus }
    }
    types: httpRequestsAdaptiveGroups(limit: 200, filter: {#{on}}) {
      count sum { edgeResponseBytes } dimensions { edgeResponseContentTypeName }
    }
  GRAPHQL
end

totals = Hash.new { |h, name| h[name] = {} }
(detail_start..last_day).each do |day|
  detail(zone, day, page_view, human).each do |name, groups|
    groups.each do |g|
      total = totals[name][g['dimensions']] ||= { 'count' => 0, 'dimensions' => g['dimensions'] }
      total['count'] += g['count']
      (g['sum'] || {}).each { |field, value| (total['sum'] ||= Hash.new(0))[field] += value }
    end
  end
  sleep 0.5 # stay well under the API's rate limit
end
totals.each { |name, groups| data[name] = groups.values.sort_by { |g| -g['count'] } }
%w[kinds feeds pages referrers countries ai agents cache types].each { |name| data[name] ||= [] }

previous = File.exist?(OUTPUT) ? JSON.parse(File.read(OUTPUT)) : {}

# --- Daily totals for every kind of visitor, kept beyond Cloudflare's year. ---
daily = (previous['daily'] || []).to_h { |d| [d['date'], d] }
data['daily'].each do |g|
  daily[g['dimensions']['date']] = {
    'date' => g['dimensions']['date'],
    'page_views' => g['sum']['pageViews'],
    'requests' => g['sum']['requests'],
    'visitors' => g['uniq']['uniques'],
    'megabytes' => (g['sum']['bytes'] / 1e6).round,
    'cached' => g['sum']['cachedRequests']
  }
end

# --- Page views a day by kind of visitor. ---
kinds = (previous['kinds'] || []).to_h { |d| [d['date'], d] }
fresh = Hash.new { |h, date| h[date] = { 'date' => date, 'humans' => 0, 'suspicious' => 0, 'bots' => 0, 'feeds' => 0 } }
(detail_start..last_day).each { |d| fresh[d.to_s] }
data['kinds'].each do |g|
  dims = g['dimensions']
  kind = if !BROWSERS.include?(dims['userAgentBrowser']) then 'bots'
         elsif %w[HTTP/2 HTTP/3].include?(dims['clientRequestHTTPProtocol']) then 'humans'
         else 'suspicious'
         end
  fresh[dims['date']][kind] += g['count']
end
data['feeds'].each { |g| fresh[g['dimensions']['date']]['feeds'] += g['count'] }

# Cloudflare samples these logs, and how coarsely varies from one request to
# the next: counts can come back rounded to tens one time and to thousands the
# next. The rounding shows up as a common factor of the counts ("grain"), so a
# day is only replaced by a reading at least as fine as the one already saved.
grain = data['kinds'].map { |g| g['count'] }.reduce(0) { |a, b| a.gcd(b) }
fresh.each_value { |day| day['grain'] = grain }
fresh.each do |date, day|
  saved = kinds[date]
  kinds[date] = day if saved.nil? || (grain.positive? && grain <= saved.fetch('grain', grain))
end
warn "Kept saved visitor counts: this reading is rounded to #{grain}" if kinds.values.last['grain'] != grain

# --- Most read: last month, and a running total that outlives retention. ---
recent = Hash.new(0)
by_day = Hash.new { |h, date| h[date] = Hash.new(0) }
data['pages'].each do |g|
  path = g['dimensions']['clientRequestPath']
  recent[path] += g['count']
  by_day[g['dimensions']['date']][path] += g['count']
end

all_time = previous['all_time'] || { 'since' => detail_start.to_s, 'through' => (detail_start - 1).to_s, 'paths' => {} }
by_day.keys.sort.each do |date|
  next unless date > all_time['through']

  by_day[date].each do |path, views|
    all_time['paths'][path] = all_time['paths'].fetch(path, 0) + views if path =~ POST_PATH
  end
end
all_time['through'] = last_day.to_s

ranked = recent.sort_by { |path, views| [-views, path] }
writing = ranked.select { |path, _| path =~ POST_PATH }.first(15).map { |path, views| { 'path' => path, 'views' => views } }
other_pages = ranked.reject { |path, _| path =~ POST_PATH || path =~ /\.(php|aspx?|env|git)|wp-|\/\./ }
                    .first(10).map { |path, views| { 'path' => path, 'views' => views } }

# --- Referrers. ---
referrers = Hash.new(0)
data['referrers'].each do |g|
  host = g['dimensions']['clientRefererHost'].sub(/:\d+\z/, '').sub(/\Awww\./, '')
  next if host.empty? || host.end_with?(ZONE_NAME)

  name = REFERRERS.find { |pattern, _| host =~ pattern }&.last || host
  referrers[name] += g['count']
end
referrers = referrers.sort_by { |name, views| [-views, name] }.first(15).map { |name, views| { 'name' => name, 'views' => views } }

# --- Countries. ---
human_views = data['countries'].sum { |g| g['count'] }
countries = data['countries'].first(15).map do |g|
  code = g['dimensions']['clientCountryName']
  { 'name' => COUNTRIES.fetch(code, code), 'views' => g['count'], 'share' => share(g['count'], human_views) }
end

# --- AI assistants fetching pages to answer someone. ---
ai_pages = Hash.new(0)
ai_agents = Hash.new(0)
data['ai'].each do |g|
  agent = g['dimensions']['userAgent'][AI_ASSISTANT, 1]
  next unless agent

  ai_pages[g['dimensions']['clientRequestPath']] += g['count']
  ai_agents[AI_NAMES.fetch(agent, agent)] += g['count']
end
ai = {
  'pages' => ai_pages.sort_by { |path, n| [-n, path] }.first(15).map { |path, n| { 'path' => path, 'fetches' => n } },
  'assistants' => ai_agents.sort_by { |name, n| [-n, name] }.map { |name, n| { 'name' => name, 'fetches' => n } }
}

# --- Bots: everything that does not claim to be a browser or a feed reader.
# Requests for the feed itself are left out, so feed readers mostly are too. ---
bots = Hash.new { |h, name| h[name] = { 'name' => name, 'kind' => nil, 'requests' => 0 } }
data['agents'].each do |g|
  user_agent = g['dimensions']['userAgent']
  next if BROWSERS.include?(g['dimensions']['userAgentBrowser']) || user_agent =~ FEED_READER

  name = agent_name(user_agent)
  bot = bots[name]
  bot['kind'] ||= agent_kind(user_agent) unless name == 'Incomplete browser user agent'
  bot['requests'] += g['count']
end
bot_requests = bots.values.sum { |b| b['requests'] }
bots = bots.values.sort_by { |b| [-b['requests'], b['name']] }.first(15)
bots.each { |b| b['share'] = share(b['requests'], bot_requests) }

# --- Feed subscribers on the last full day. ---
aggregators = {}
other_readers = 0
data['feedReaders'].each do |g|
  user_agent = g['dimensions']['userAgent']
  if user_agent =~ /(\d+)\s+subscribers?/i
    count = Regexp.last_match(1).to_i
    # An aggregator can fetch several times a day; keep its largest report.
    key = user_agent.sub(/\d+\s+subscribers?/i, '').strip
    aggregators[key] = [aggregators.fetch(key, 0), count].max
  else
    other_readers += 1
  end
end
feed_subscribers = {
  'date' => last_day.to_s,
  'aggregators' => aggregators.values.sum,
  'others' => other_readers,
  'total' => aggregators.values.sum + other_readers
}

# --- Delivery. ---
total_requests = data['cache'].sum { |g| g['count'] }
cache = data['cache'].first(6).map do |g|
  status = g['dimensions']['cacheStatus']
  { 'name' => CACHE_NAMES.fetch(status, status.capitalize), 'requests' => g['count'], 'share' => share(g['count'], total_requests) }
end

bytes_by_type = Hash.new(0)
data['types'].each { |g| bytes_by_type[FILE_TYPES.fetch(g['dimensions']['edgeResponseContentTypeName'], 'Other')] += g['sum']['edgeResponseBytes'] }
total_bytes = bytes_by_type.values.sum
file_types = bytes_by_type.sort_by { |_, bytes| -bytes }.map do |name, bytes|
  { 'name' => name, 'megabytes' => (bytes / 1e6).round, 'share' => share(bytes, total_bytes) }
end

speed = data['speed'].first

snapshot = {
  'zone' => ZONE_NAME,
  'updated' => today.to_s,
  'detail' => { 'days' => DETAIL_DAYS, 'from' => detail_start.to_s, 'to' => last_day.to_s },
  'daily' => daily.values.sort_by { |d| d['date'] },
  'kinds' => kinds.values.sort_by { |d| d['date'] },
  'writing' => writing,
  'all_time' => all_time,
  'pages' => other_pages,
  'referrers' => referrers,
  'countries' => countries,
  'ai' => ai,
  'bots' => bots,
  'feed_subscribers' => feed_subscribers,
  'delivery' => {
    'cache' => cache,
    'file_types' => file_types,
    'ttfb_p50' => speed && speed['quantiles']['edgeTimeToFirstByteMsP50'].round,
    'ttfb_p95' => speed && speed['quantiles']['edgeTimeToFirstByteMsP95'].round
  }
}

File.write(OUTPUT, JSON.pretty_generate(snapshot) + "\n")
puts "Wrote #{OUTPUT}: #{snapshot['daily'].size} days of totals, #{snapshot['kinds'].size} days by kind of visitor"
