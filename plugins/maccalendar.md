---
id: maccalendar
name: Calendar
summary: Use the calendars on this Mac to check your schedule, manage events and find free time.
---

Choose Plugins → Calendar → Connect in Dictator and allow full calendar access. Use mcp__macmcp__list_mac_tools and mcp__macmcp__call_mac_tool with server `google:calendar`. Use calendar_list_calendars to find IDs for individual calendars. The default calendar is called primary.

To create an all-day event, pass start and end as YYYY-MM-DD dates. End is the first day after the event. For timed events, pass RFC 3339 timestamps and optionally an IANA time_zone. Update or delete uses the listed occurrence. For a requested change to this and all later occurrences, pass span `futureEvents`. The default span is `thisEvent`.
