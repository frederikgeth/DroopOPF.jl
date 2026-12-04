# Reporting layer: psse series.

"""Allowlisted diagnostic with no paths, names, identifiers, hashes, counts,
operating values, exception text or source metadata. Manual organizational review
is still required before sharing even these aggregate status flags.
"""
psse_series_diagnostic(series::PSSETimeSeries)=Dict(
    "schema"=>"droopopf-raw-series-status-v1",
    "import_status"=>all(get(get(r,"avr_policy",Dict("qualified"=>true)),"qualified",false) for r in series.build_reports) ? "compatible" : "control_policy_unqualified",
    "saved_replay"=>all(r["valid"] for r in series.saved_reports) ? "passed" : "not_qualified",
    "security_status"=>"not_run")

_psse_html(x)=replace(string(x),'&'=>"&amp;",'<'=>"&lt;",'>'=>"&gt;",'"'=>"&quot;",'\''=>"&#39;")

"""Write a confidential offline change browser to an IO opened by the caller.
No remote assets or network requests. Keep the generated HTML outside Git and
cloud sync; it contains private source identities and values, not shareable diagnostics.
"""
function write_psse_series_inspection(io::IO,inspection::PSSESeriesInspection)
    print(io,"""<!doctype html><html lang="en"><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>Local RAW changes — confidential</title>
<style>body{font:16px system-ui;margin:24px}table{border-collapse:collapse;width:100%}td,th{padding:8px;border-bottom:1px solid #888;text-align:left;overflow-wrap:anywhere}input{padding:8px} .scroll{overflow:auto}</style>
<h1>RAW period changes — confidential</h1>
<p>Consecutive-period comparisons. Major changes include commitment, equipment, topology and limits. No security qualification.</p>
<label>Filter <input id="search" type="search"></label>
<label><input id="operating" type="checkbox"> Include load, dispatch and saved voltage changes</label>
<p id="count" aria-live="polite"></p><div class="scroll"><table><thead><tr>
<th>Periods</th><th>Category</th><th>Section</th><th>Identity</th><th>Field</th><th>Before</th><th>After</th>
</tr></thead><tbody>""")
    for c in inspection.changes
        print(io,"<tr data-category=\"",c.category,"\">")
        for value in ("$(c.from_period) → $(c.to_period)",c.category,c.section,c.identity,c.field,c.before,c.after)
            print(io,"<td>",_psse_html(value),"</td>")
        end
        print(io,"</tr>")
    end
    print(io,"""</tbody></table></div><script>
const rows=[...document.querySelectorAll('tbody tr')], search=document.getElementById('search'), operating=document.getElementById('operating');
function update(){let n=0;for(const row of rows){row.hidden=(!operating.checked&&row.dataset.category==='operating_point')||!row.textContent.toLowerCase().includes(search.value.toLowerCase());if(!row.hidden)n++;}document.getElementById('count').textContent=n+' of '+rows.length+' changes shown';}
search.addEventListener('input',update);operating.addEventListener('change',update);update();
</script></html>""")
    nothing
end
