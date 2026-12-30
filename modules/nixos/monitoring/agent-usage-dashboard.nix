# Grafana dashboard for Claude Code usage, from the hourly agent:* history.

{
  lib,
  dashboard,
  dashboardLink,
  panel,
  stat,
  statOptions,
  barGauge,
  table,
  target,
  legendOptions,
  archiveDatasource,
}:

let
  live = {
    type = "prometheus";
    uid = "prometheus";
  };

  variable = name: label: metric: {
    inherit name label;
    type = "query";
    datasource = archiveDatasource;
    query = {
      query = "label_values(${metric}, ${if name == "host" then "instance" else name})";
      refId = "StandardVariableQuery";
    };
    definition = "label_values(${metric}, ${if name == "host" then "instance" else name})";
    refresh = 2;
    sort = 1;
    multi = true;
    includeAll = true;
    allValue = ".*";
    current = {
      text = "All";
      value = "$__all";
      selected = true;
    };
    options = [ ];
  };

  work = ''category=~"$category",project=~"$project",activity=~"$activity",instance=~"$host"'';
  spend = ''${work},model=~"$model"'';

  over =
    window: record: matchers:
    "sum_over_time(agent:${record}:1h{${matchers}}[${window}])";
  starting =
    window: record: matchers:
    "sum_over_time(agent:${record}:1h{${matchers}}[${window}] offset -${window})";
  total = over "$__range";

  sum = by: expr: if by == "" then "sum(${expr})" else "sum by (${by}) (${expr})";

  named =
    label: fallback: expr:
    ''label_replace(${expr}, "${label}", "${fallback}", "${label}", "")'';

  hours = "suffix:h";
  inHours = expr: "(${expr}) / 3600";

  plain = {
    mode = "fixed";
    fixedColor = "text";
  };

  withThresholds =
    steps: p:
    lib.recursiveUpdate p {
      fieldConfig.defaults = {
        color.mode = "thresholds";
        thresholds = {
          mode = "absolute";
          inherit steps;
        };
      };
    };

  scaled = unit: if unit == hours then inHours else lib.id;

  headline =
    title: unit: expr:
    stat {
      inherit title unit;
      w = 4;
      h = 4;
      decimals =
        if unit == "currencyUSD" then
          2
        else if unit == hours || unit == "percentunit" then
          1
        else
          null;
      color = plain;
      options = statOptions // {
        graphMode = "none";
      };
      targets = [
        (target {
          expr = "${scaled unit expr} or vector(0)";
          instant = true;
        })
      ];
    };

  lines =
    {
      title,
      by,
      record,
      matchers,
      unit,
      w ? 12,
      h ? 11,
      fallback ? "none",
    }:
    {
      maxDataPoints = 20;
    }
    // panel "timeseries" {
      color.mode = "palette-classic";
      inherit
        title
        unit
        w
        h
        ;
      custom = {
        lineInterpolation = "smooth";
        lineWidth = 2;
        fillOpacity = 0;
        showPoints = "never";
      };
      options = legendOptions // {
        legend = {
          displayMode = "table";
          placement = if w == 24 then "right" else "bottom";
          showLegend = true;
          calcs = [ "sum" ];
          sortBy = "Total";
          sortDesc = true;
        };
        tooltip = {
          mode = "multi";
          sort = "desc";
        };
      };
      targets = [
        (target {
          expr = "topk_avg(6, ${
            named by fallback (scaled unit (sum by (starting "$__interval" record matchers)))
          } default 0, \"${by}=other\") and on() (time() + step() <= now())";
          legend = "{{${by}}}";
          interval = "1h";
        })
      ];
    };

  ranked =
    {
      title,
      by,
      record,
      matchers,
      unit,
      w ? 8,
      h ? 6,
      fallback ? "none",
    }:
    barGauge {
      inherit
        title
        unit
        w
        h
        ;
      min = 0;
      color = {
        mode = "fixed";
        fixedColor = "blue";
      };
      options = {
        displayMode = "basic";
        orientation = "horizontal";
        reduceOptions = {
          calcs = [ ];
          fields = "/^Value$/";
          values = true;
          limit = 15;
        };
        showUnfilled = true;
        valueMode = "text";
        sizing = "manual";
        minVizHeight = 14;
        maxVizHeight = 22;
        namePlacement = "left";
        text = {
          titleSize = 12;
          valueSize = 13;
        };
      };
      targets = [
        (target {
          expr = named by fallback "${scaled unit (sum by (total record matchers))} > 0";
          instant = true;
          format = "table";
        })
      ];
      transformations = [
        {
          id = "organize";
          options.excludeByName.Time = true;
        }
        {
          id = "sortBy";
          options.sort = [
            {
              field = "Value";
              desc = true;
            }
          ];
        }
      ];
    };

  accountLimit =
    name: expr:
    "max by (account, window) (last_over_time(${name}[7d]) and on (account, window, instance) topk by (account, window) (1, last_over_time(agent_limit_read_at_seconds[7d])))${expr}";

  limitNames =
    expr:
    ''label_replace(label_replace(${expr}, "window", "5 hours", "window", "five_hour"), "window", "week", "window", "seven_day")'';

  wide = w: p: p // { inherit w; };

  page =
    args:
    dashboard (
      {
        datasource = "prometheus-archive";
        from = "now-7d";
        refresh = "5m";
        tags = [ "agents" ];
        variables = [
          (variable "category" "Category" "agent:cost_usd:1h")
          (variable "project" "Project" "agent:cost_usd:1h")
          (variable "activity" "Activity" "agent:cost_usd:1h")
          (variable "model" "Model" "agent:cost_usd:1h")
          (variable "host" "Host" "agent:cost_usd:1h")
        ];
      }
      // args
    );
in

{
  "agents.json" = page {
    uid = "agents";
    title = "Agent usage";
    links = [ (dashboardLink "Details" "agent-details") ];
    panels = [
      (wide 6 (headline "Cost" "currencyUSD" (sum "" (total "cost_usd" spend))))
      (wide 6 (headline "Tokens" "short" (sum "" (total "tokens" spend))))
      (wide 6 (headline "Claude time" hours (sum "" (total "seconds" ''${work},kind="claude"''))))
      (wide 6 (headline "Tool time" hours (sum "" (total "seconds" ''${work},kind="tools"''))))
      (withThresholds
        [
          {
            color = "blue";
            value = null;
          }
          {
            color = "orange";
            value = 0.75;
          }
          {
            color = "red";
            value = 0.9;
          }
        ]
        (barGauge {
          title = "Usage limits";
          description = "Share of each plan limit used at the last reading, reset windows shown as zero.";
          unit = "percentunit";
          w = 12;
          h = 5;
          min = 0;
          max = 1;
          datasource = live;
          targets = [
            (target {
              expr = limitNames "${accountLimit "agent_limit_used_ratio" ""} * (${accountLimit "agent_limit_resets_at_seconds" ""} >bool time())";
              legend = "Account {{account}}, {{window}}";
              instant = true;
            })
          ];
        })
      )
      (stat {
        title = "Time to reset";
        unit = "dtdurations";
        color = plain;
        w = 12;
        h = 5;
        decimals = 1;
        datasource = live;
        options = statOptions // {
          graphMode = "none";
          text = {
            titleSize = 14;
            valueSize = 24;
          };
        };
        targets = [
          (target {
            expr = limitNames "(${accountLimit "agent_limit_resets_at_seconds" ""} - time()) > 0";
            legend = "Account {{account}}, {{window}}";
            instant = true;
          })
        ];
      })
      (lines {
        title = "Cost by category";
        by = "category";
        record = "cost_usd";
        matchers = spend;
        unit = "currencyUSD";
        w = 24;
        h = 12;
      })
      (ranked {
        title = "Cost by project";
        by = "project";
        record = "cost_usd";
        matchers = spend;
        unit = "currencyUSD";
        w = 8;
        h = 10;
      })
      (ranked {
        title = "Cost by category, ranked";
        by = "category";
        record = "cost_usd";
        matchers = spend;
        unit = "currencyUSD";
        w = 16;
        h = 10;
      })
    ];
  };

  "agent-details.json" = page {
    uid = "agent-details";
    title = "Agent usage details";
    links = [ (dashboardLink "Agent usage" "agents") ];
    panels = [
      (headline "Sessions" "short" (sum "" (total "sessions" work)))
      (headline "Cache reads" "percentunit"
        "${sum "" (total "tokens" ''${spend},type="cacheRead"'')} / ${sum "" (total "tokens" ''${spend},type!="output"'')}"
      )
      (table {
        title = "Cost by category and activity";
        w = 24;
        h = 13;
        unit = "currencyUSD";
        decimals = 2;
        custom.minWidth = 70;
        overrides = [
          {
            matcher = {
              id = "byName";
              options = "category\\activity";
            };
            properties = [
              {
                id = "custom.width";
                value = 240;
              }
            ];
          }
        ];
        targets = [
          (target {
            expr = sum "category, activity" (total "cost_usd" spend);
            instant = true;
            format = "table";
          })
        ];
        transformations = [
          {
            id = "groupingToMatrix";
            options = {
              rowField = "category";
              columnField = "activity";
              valueField = "Value";
              emptyValue = "zero";
            };
          }
        ];
      })
      (lines {
        title = "Claude time by category";
        by = "category";
        record = "seconds";
        matchers = ''${work},kind="claude"'';
        unit = hours;
      })
      (lines {
        title = "Tokens by category";
        by = "category";
        record = "tokens";
        matchers = spend;
        unit = "short";
      })
      (lines {
        title = "Cost by model";
        by = "model";
        record = "cost_usd";
        matchers = spend;
        unit = "currencyUSD";
      })
      (lines {
        title = "Tokens by type";
        by = "type";
        record = "tokens";
        matchers = spend;
        unit = "short";
      })
      (ranked {
        title = "Cost by skill";
        by = "skill";
        fallback = "no skill";
        record = "cost_usd";
        matchers = spend;
        unit = "currencyUSD";
      })
      (ranked {
        title = "Cost by agent";
        by = "agent";
        fallback = "no agent";
        record = "cost_usd";
        matchers = spend;
        unit = "currencyUSD";
      })
      (ranked {
        title = "Cost by MCP server";
        by = "mcp";
        fallback = "no MCP server";
        record = "cost_usd";
        matchers = spend;
        unit = "currencyUSD";
      })
      (ranked {
        title = "Cost by main or subagent";
        by = "source";
        record = "cost_usd";
        matchers = spend;
        unit = "currencyUSD";
        h = 6;
      })
      (ranked {
        title = "Cost by effort";
        by = "effort";
        fallback = "not set";
        record = "cost_usd";
        matchers = spend;
        unit = "currencyUSD";
        h = 6;
      })
      (ranked {
        title = "Time by tool";
        by = "tool";
        record = "tool_seconds";
        matchers = work;
        unit = hours;
      })
      (ranked {
        title = "Failed tool calls";
        by = "tool";
        record = "tool_calls";
        matchers = ''${work},success="false"'';
        unit = "short";
      })
      (ranked {
        title = "Edit decisions";
        by = "decision";
        record = "edit_decisions";
        matchers = work;
        unit = "short";
      })
      (headline "Commits" "short" (sum "" (total "commits" work)))
      (headline "Pull requests" "short" (sum "" (total "pull_requests" work)))
      (headline "Lines added" "short" (sum "" (total "lines" ''${work},type="added"'')))
      (headline "Lines removed" "short" (sum "" (total "lines" ''${work},type="removed"'')))
      (headline "API errors" "short" (sum "" (total "api_errors" spend)))
      (headline "Tool calls" "short" (sum "" (total "tool_calls" work)))
    ];
  };
}
