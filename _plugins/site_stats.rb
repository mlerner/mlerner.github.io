# Computes writing statistics at build time and exposes them to templates as
# `site.data.stats` (rendered by /stats.html).

require 'date'

module Jekyll
  class SiteStatsGenerator < Generator
    safe true
    priority :low

    MONTHS = %w[Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec].freeze
    WEEKDAYS = %w[Mon Tue Wed Thu Fri Sat Sun].freeze

    def generate(site)
      decorate_traffic(site)
      posts = site.posts.docs
                  .reject { |p| p.data['draft'] || p.data['paid'] }
                  .sort_by(&:date)
      return if posts.empty?

      rows = posts.map { |p| describe(p) }
      words = rows.map { |r| r['words'] }
      total_words = words.sum
      first = posts.first.date
      last = posts.last.date

      site.data['stats'] = {
        'posts' => rows.size,
        'words' => total_words,
        'average_words' => total_words / rows.size,
        'median_words' => median(words),
        # At ~250 words per minute.
        'reading_hours' => (total_words / 250.0 / 60).round(1),
        'sidenotes' => rows.sum { |r| r['sidenotes'] },
        'links' => rows.sum { |r| r['links'] },
        'hn' => rows.count { |r| r['hn'] },
        'fragments' => collection_size(site, 'fragments'),
        'first_date' => first,
        'last_date' => last,
        'years' => by_year(rows),
        'months' => MONTHS,
        'calendar' => calendar(rows),
        'weekdays' => weekdays(rows),
        'longest' => rows.sort_by { |r| -r['words'] }.first(10),
        'streak' => longest_weekly_streak(posts)
      }
    end

    private

    # Prepares the Cloudflare snapshot (see script/fetch_cloudflare.rb) for
    # display: bar widths, month labels and post titles for the top pages.
    def decorate_traffic(site)
      traffic = site.data['cloudflare']
      return unless traffic

      months = traffic['months'] || []
      months.each { |m| m['label'] = Date.strptime(m['month'], '%Y-%m').strftime('%b %Y') }
      add_percentages(months, 'page_views')
      add_percentages(traffic['countries'] || [], 'requests')

      pages = traffic.dig('top_pages', 'pages') || []
      titles = site.posts.docs.to_h { |p| [p.url, p.data['title']] }
      pages.each { |p| p['title'] = titles[p['path']] || p['path'].sub(%r{\A/\d{4}/\d{2}/\d{2}/}, '').sub(/\.html\z/, '').tr('-', ' ') }
    end

    def describe(post)
      raw = post.content.to_s
      {
        'title' => post.data['title'],
        'url' => post.url,
        'date' => post.date,
        'year' => post.date.year,
        'month' => post.date.month,
        'wday' => (post.date.wday + 6) % 7, # Monday = 0
        'words' => count_words(raw),
        'sidenotes' => raw.scan(/\{%-?\s*sidenote\b/).size,
        'links' => raw.scan(/\]\(\s*(?:https?:|\/)/).size,
        'hn' => !post.data['hn'].to_s.empty?
      }
    end

    # Counts prose words: sidenote text is kept, other Liquid tags, code
    # fences, link targets and HTML are dropped.
    def count_words(raw)
      text = raw.gsub(/^```.*?^```/m, ' ')
      text = text.gsub(/\{%-?\s*(?:sidenote|marginnote)\s+\S+\s+(.*?)-?%\}/m) { " #{Regexp.last_match(1)} " }
      text = text.gsub(/\{%.*?%\}|\{\{.*?\}\}/m, ' ')
      text = text.gsub(/!?\[([^\]]*)\]\([^)]*\)/, '\1')
      text = text.gsub(/<[^>]+>/, ' ').gsub(%r{https?://\S+}, ' ')
      text.scan(/[[:alnum:]][[:alnum:]'’\-]*/).size
    end

    def median(values)
      sorted = values.sort
      mid = sorted.size / 2
      sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    end

    def collection_size(site, name)
      site.collections[name] ? site.collections[name].docs.size : 0
    end

    def by_year(rows)
      range = (rows.first['year']..rows.last['year'])
      years = range.map do |year|
        in_year = rows.select { |r| r['year'] == year }
        words = in_year.sum { |r| r['words'] }
        {
          'year' => year,
          'posts' => in_year.size,
          'words' => words,
          'average_words' => in_year.empty? ? 0 : words / in_year.size
        }
      end
      add_percentages(years, 'posts')
      add_percentages(years, 'words')
      years
    end

    def calendar(rows)
      counts = rows.group_by { |r| [r['year'], r['month']] }
      max = counts.values.map(&:size).max
      (rows.first['year']..rows.last['year']).map do |year|
        cells = (1..12).map do |month|
          count = (counts[[year, month]] || []).size
          # Four shade levels above zero.
          level = count.zero? ? 0 : ((count.to_f / max) * 4).ceil
          { 'month' => MONTHS[month - 1], 'count' => count, 'level' => level }
        end
        { 'year' => year, 'cells' => cells }
      end
    end

    def weekdays(rows)
      days = WEEKDAYS.each_with_index.map do |name, i|
        { 'name' => name, 'posts' => rows.count { |r| r['wday'] == i } }
      end
      add_percentages(days, 'posts')
      days
    end

    # Adds `<key>_pct`: each value as a percentage of the largest, for bar widths.
    def add_percentages(items, key)
      return if items.empty?

      max = items.map { |i| i[key] }.max.to_f
      items.each do |i|
        i["#{key}_pct"] = max.zero? ? 0 : (i[key] / max * 100).round(1)
      end
    end

    # Longest run of consecutive ISO weeks that each have at least one post.
    def longest_weekly_streak(posts)
      weeks = posts.map { |p| monday_of(p.date) }.uniq.sort
      best = { 'weeks' => 0 }
      run_start = nil
      prev = nil
      weeks.each do |week|
        run_start = week unless prev && (week - prev) == 7
        length = ((week - run_start) / 7).to_i + 1
        if length > best['weeks']
          best = { 'weeks' => length, 'from' => run_start.to_time, 'to' => (week + 6).to_time }
        end
        prev = week
      end
      best
    end

    def monday_of(time)
      date = time.to_date
      date - ((date.wday + 6) % 7)
    end
  end
end
