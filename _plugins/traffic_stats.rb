# Prepares the Cloudflare snapshot in _data/cloudflare.json (written by
# script/fetch_cloudflare.rb) for /stats.html: summary rows, post titles and
# the daily charts, which are drawn here as inline SVG.

require 'date'
require 'json'

module Jekyll
  class TrafficStatsGenerator < Generator
    safe true
    priority :low

    WIDTH = 760
    HEIGHT = 190
    LEFT = 52
    RIGHT = 8
    TOP = 10
    BOTTOM = 24

    def generate(site)
      traffic = site.data['cloudflare']
      return unless traffic

      daily = traffic['daily'] || []
      kinds = traffic['kinds'] || []
      return if daily.empty? || kinds.empty?

      kinds.each { |k| k['all_bots'] = k['bots'] + k['suspicious'] }
      traffic['from'] = daily.first['date']
      traffic['to'] = daily.last['date']
      traffic['summary'] = summary(kinds)
      traffic['bots_per_human'] = ratio(kinds)
      # The five visitor charts share one time axis so they can be read against
      # each other: the days there is detail for. Totals go back further, and
      # get their own pair of charts for as long as they do.
      recent = daily.select { |d| d['date'] >= kinds.first['date'] }
      traffic['longer'] = daily.size > recent.size
      traffic['charts'] = {
        'page_views' => chart(recent, 'page_views', '#6b6b63', 'page views'),
        'visitors' => chart(recent, 'visitors', '#6b6b63', 'visitors'),
        'all_page_views' => chart(daily, 'page_views', '#6b6b63', 'page views'),
        'all_visitors' => chart(daily, 'visitors', '#6b6b63', 'visitors'),
        'humans' => chart(kinds, 'humans', '#257de0', 'page views'),
        'feeds' => chart(kinds, 'feeds', '#f47230', 'fetches'),
        'bots' => chart(kinds, 'all_bots', '#00b894', 'page views')
      }

      titles = site.posts.docs.to_h { |p| [p.url, p.data['title']] }
      # Crawlers also ask for posts that were never published; those get a name
      # but no link.
      label = lambda do |row|
        row['title'] = titles[row['path']] || title_from(row['path'])
        row['exists'] = titles.key?(row['path'])
      end
      (traffic['writing'] || []).each(&label)
      (traffic.dig('ai', 'pages') || []).each(&label)
      all_time = traffic['all_time'] || {}
      all_time['top'] = (all_time['paths'] || {}).sort_by { |path, views| [-views, path] }.first(15).map do |path, views|
        { 'path' => path, 'views' => views, 'title' => titles[path] || title_from(path), 'exists' => titles.key?(path) }
      end
      # Until the running totals cover more days than the recent window, the
      # two lists are the same list.
      pairs = ->(rows) { rows.map { |row| [row['path'], row['views']] } }
      all_time['same_as_recent'] = pairs.call(all_time['top']) == pairs.call(traffic['writing'] || [])
    end

    private

    def summary(kinds)
      rows = [['Humans', 'humans'], ['Suspicious browsers', 'suspicious'], ['Bots', 'bots'], ['Feed readers', 'feeds']]
      rows.map do |name, key|
        values = kinds.map { |k| k[key] }
        { 'name' => name, 'last' => values.last, 'week' => average(values.last(7)), 'month' => average(values.last(30)) }
      end
    end

    def average(values)
      values.empty? ? 0 : (values.sum.to_f / values.size).round
    end

    def ratio(kinds)
      recent = kinds.last(30)
      humans = recent.sum { |k| k['humans'] }
      humans.zero? ? nil : (recent.sum { |k| k['all_bots'] }.to_f / humans).round
    end

    # A post that is not in this checkout still gets a readable name.
    def title_from(path)
      return path unless path =~ %r{\A/\d{4}/\d{2}/\d{2}/(.+)\.html\z}

      Regexp.last_match(1).tr('-', ' ').sub(/\A./, &:upcase)
    end

    # Rounds a maximum up to a value whose half is also a clean number.
    def nice_max(max)
      return 10 if max <= 10

      magnitude = 10**Math.log10(max).floor
      step = [1, 2, 4, 5, 8, 10].find { |s| s * magnitude >= max }
      step * magnitude
    end

    def number(value)
      value.to_s.reverse.scan(/\d{1,3}/).join(',').reverse
    end

    # One series as an area chart: a 2px line over a light wash, three
    # gridlines and a label for each month (or each week for short ranges).
    def chart(rows, key, color, unit)
      points = rows.map { |r| [Date.parse(r['date']), r[key]] }
      top = nice_max(points.map(&:last).max)
      first = points.first.first
      span = [(points.last.first - first).to_i, 1].max
      plot_w = WIDTH - LEFT - RIGHT
      plot_h = HEIGHT - TOP - BOTTOM
      x = ->(date) { (LEFT + (date - first).to_f / span * plot_w).round(1) }
      y = ->(value) { (TOP + plot_h - value.to_f / top * plot_h).round(1) }

      line = points.map { |date, value| "#{x.call(date)},#{y.call(value)}" }.join(' ')
      area = "#{LEFT},#{TOP + plot_h} #{line} #{LEFT + plot_w},#{TOP + plot_h}"
      grid = [0, top / 2, top].map do |value|
        %(<line x1="#{LEFT}" x2="#{WIDTH - RIGHT}" y1="#{y.call(value)}" y2="#{y.call(value)}" class="grid"/>) +
          %(<text x="#{LEFT - 8}" y="#{y.call(value) + 4}" text-anchor="end">#{number(value)}</text>)
      end

      data = points.map { |date, value| [date.strftime('%b %-d, %Y'), value] }
      <<~SVG
        <svg class="stats-chart" viewBox="0 0 #{WIDTH} #{HEIGHT}" role="img" aria-label="#{unit.capitalize} a day, #{data.first.first} to #{data.last.first}" data-left="#{LEFT}" data-right="#{WIDTH - RIGHT}" data-top="#{TOP}" data-bottom="#{TOP + plot_h}" data-max="#{top}" data-unit="#{unit}" data-color="#{color}" data-points='#{data.to_json}'>
          #{grid.join}
          #{ticks(points, x).join}
          <polygon points="#{area}" fill="#{color}" fill-opacity="0.12"/>
          <polyline points="#{line}" fill="none" stroke="#{color}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>
        </svg>
      SVG
    end

    def ticks(points, x)
      first = points.first.first
      last = points.last.first
      dates = if last - first > 70
                (first..last).select { |d| d.day == 1 }
              else
                (first..last).select(&:monday?)
              end
      dates.each_with_index.map do |date, i|
        text = if last - first <= 70 then date.strftime('%b %-d')
               elsif i.zero? || date.month == 1 then date.strftime('%b %Y')
               else date.strftime('%b')
               end
        %(<text x="#{x.call(date)}" y="#{HEIGHT - 6}" text-anchor="middle">#{text}</text>)
      end
    end
  end
end
