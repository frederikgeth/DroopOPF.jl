# Reporting layer: psse zone.

"""Write confidential per-period network-build reports to a caller-opened local IO.
For zone series these include selected reference and all fixed boundary exchanges.
Never transfer this report through the status-only diagnostic channel.
"""
function write_psse_series_build_report(io::IO,series::PSSETimeSeries)
    JSON.json(io,_json_data(series.build_reports);pretty=true);println(io)
    nothing
end

"""Confidential offline viewer with the network-build report and change browser."""
function write_psse_series_inspection(io::IO,series::PSSETimeSeries)
    buffer=IOBuffer();write_psse_series_inspection(buffer,inspect_psse_series(series))
    html=String(take!(buffer))
    build="<details><summary>Network build report (confidential)</summary><pre>"*
        _psse_html(JSON.json(_json_data(series.build_reports);pretty=true))*"</pre></details>"
    print(io,replace(html,"<label>Filter"=>build*_psse_ibr_fit_html(series.ibr_fits)*"<label>Filter";count=1))
    nothing
end
