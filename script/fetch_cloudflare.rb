#!/usr/bin/env ruby
# Fetches traffic analytics for the site from Cloudflare and writes a snapshot
# to _data/cloudflare.json, which /stats.html renders.
#
#   CLOUDFLARE_API_TOKEN=... ruby script/fetch_cloudflare.rb   (or: rake cloudflare)
#
# The token needs Zone > Zone > Read and Zone > Analytics > Read.
#
# Cloudflare only keeps about a year of daily data, so months already in the
# snapshot are kept and only the months Cloudflare still has are refreshed.
# Running this every so often accumulates a longer history.

require 'date'
require 'json'
require 'net/http'
require 'uri'

ZONE_NAME = ENV.fetch('CLOUDFLARE_ZONE', 'micahlerner.com')
OUTPUT = File.expand_path('../_data/cloudflare.json', __dir__)
API = 'https://api.cloudflare.com/client/v4'.freeze
TOKEN = ENV['CLOUDFLARE_API_TOKEN'] or abort('Set CLOUDFLARE_API_TOKEN')

# Cloudflare limits: daily rollups go back ~52 weeks, per-path data ~4 weeks.
DAILY_WINDOW_DAYS = 364
PAGES_WINDOW_DAYS = 28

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
  'AR' => 'Argentina', 'ZA' => 'South Africa', 'LT' => 'Lithuania', 'BG' => 'Bulgaria'
}.freeze

def request(req)
  req['Authorization'] = "Bearer #{TOKEN}"
  uri = req.uri
  proxy = uri.find_proxy # honours HTTPS_PROXY, which Net::HTTP alone does not
  http = Net::HTTP.new(uri.host, uri.port, proxy&.host, proxy&.port, proxy&.user, proxy&.password)
  http.use_ssl = true
  http.read_timeout = 60
  res = http.request(req)
  body = JSON.parse(res.body)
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

def graphql(query, variables)
  req = Net::HTTP::Post.new(URI("#{API}/graphql"))
  req['Content-Type'] = 'application/json'
  req.body = { query: query, variables: variables }.to_json
  request(req)['data']['viewer']['zones'].first
end

today = Date.today
yesterday = today - 1
window_start = today - DAILY_WINDOW_DAYS
zone = zone_id

# One aliased query per calendar month, so that unique visitors are counted
# across the month rather than summed from daily figures.
months = []
cursor = Date.new(window_start.year, window_start.month, 1)
cursor = cursor.next_month if cursor < window_start # skip a partly expired month
while cursor <= yesterday
  months << [cursor, [cursor.next_month - 1, yesterday].min]
  cursor = cursor.next_month
end

month_fields = months.each_with_index.map do |(from, to), i|
  %(m#{i}: httpRequests1dGroups(limit: 1, filter: {date_geq: "#{from}", date_leq: "#{to}"}) ) +
    '{ sum { requests pageViews bytes } uniq { uniques } }'
end

data = graphql(<<~GRAPHQL, { zone: zone, start: window_start.to_s, end: yesterday.to_s, pagesStart: (today - PAGES_WINDOW_DAYS).to_s })
  query($zone: String!, $start: Date!, $end: Date!, $pagesStart: Date!) {
    viewer {
      zones(filter: {zoneTag: $zone}) {
        #{month_fields.join("\n      ")}
        year: httpRequests1dGroups(limit: 1, filter: {date_geq: $start, date_leq: $end}) {
          sum { requests pageViews bytes cachedRequests countryMap { clientCountryName requests } }
        }
        pages: httpRequestsAdaptiveGroups(
          limit: 40,
          filter: {date_geq: $pagesStart, date_leq: $end, requestSource: "eyeball",
                   edgeResponseContentTypeName: "html", edgeResponseStatus: 200},
          orderBy: [count_DESC]
        ) { count dimensions { clientRequestPath } }
      }
    }
  }
GRAPHQL

fresh_months = months.each_with_index.map do |(from, to), i|
  group = data["m#{i}"].first
  next unless group
  {
    'month' => from.strftime('%Y-%m'),
    'complete' => to == from.next_month - 1,
    'page_views' => group['sum']['pageViews'],
    'requests' => group['sum']['requests'],
    'bytes' => group['sum']['bytes'],
    'visitors' => group['uniq']['uniques']
  }
end.compact

previous = File.exist?(OUTPUT) ? JSON.parse(File.read(OUTPUT)) : {}
merged = (previous['months'] || []).to_h { |m| [m['month'], m] }
fresh_months.each { |m| merged[m['month']] = m }

year = data['year'].first['sum']
country_total = year['countryMap'].sum { |c| c['requests'] }
countries = year['countryMap'].sort_by { |c| -c['requests'] }.first(10).map do |c|
  code = c['clientCountryName']
  {
    'code' => code,
    'name' => COUNTRIES.fetch(code, code),
    'requests' => c['requests'],
    'share' => (c['requests'] * 100.0 / country_total).round(1)
  }
end

# Posts only: the home page, feeds and other pages are left out.
pages = data['pages']
        .map { |p| { 'path' => p['dimensions']['clientRequestPath'], 'views' => p['count'] } }
        .select { |p| p['path'] =~ %r{\A/\d{4}/\d{2}/\d{2}/.+\.html\z} }
        .first(10)

snapshot = {
  'zone' => ZONE_NAME,
  'updated' => today.to_s,
  'year' => {
    'from' => window_start.to_s,
    'to' => yesterday.to_s,
    'page_views' => year['pageViews'],
    'requests' => year['requests'],
    'gigabytes' => (year['bytes'] / 1e9).round(1),
    'cached_percent' => (year['cachedRequests'] * 100.0 / year['requests']).round
  },
  'months' => merged.values.sort_by { |m| m['month'] },
  'countries' => countries,
  'top_pages' => { 'days' => PAGES_WINDOW_DAYS, 'pages' => pages }
}

File.write(OUTPUT, JSON.pretty_generate(snapshot) + "\n")
puts "Wrote #{OUTPUT}: #{snapshot['months'].size} months, #{pages.size} top pages"
