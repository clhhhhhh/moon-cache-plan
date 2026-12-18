///|
/// Bounded batches. Keep the unconsumed bytes so UTF-8 characters split
/// across reads are decoded just once. The caller closes the file on error.
#external
type Source

///|
extern "js" fn open_source(path : String) -> Source =
  #| path => {
  #|   try {
  #|     const fs=require('node:fs');
  #|     if(!fs.statSync(path).isFile()) return undefined;
  #|     const fd=fs.openSync(path,'r');
  #|     return {fd, buf:Buffer.alloc(262144), rest:Buffer.alloc(0), eof:false,
  #|        utf:new TextDecoder('utf-8',{fatal:true,ignoreBOM:true})};
  #|   } catch(err) { return undefined; }
  #| }

///|
extern "js" fn batch(s : Source) -> String? =
  #| s => {
  #|   try {
  #|     if(s.eof) return '';
  #|     const fs=require('node:fs');
  #|     while(true) {
  #|       const n=fs.readSync(s.fd,s.buf,0,s.buf.length,null);
  #|       if(!n) { s.eof=true; return s.utf.decode(s.rest); }
  #|       const all=Buffer.concat([s.rest,s.buf.subarray(0,n)]);
  #|       const end=all.lastIndexOf(10);
  #|       if(all.length>8388608) return undefined;
  #|       if(end<0) {s.rest=all;continue;}
  #|       s.rest=all.subarray(end+1);
  #|       return s.utf.decode(all.subarray(0,end+1));
  #|     }
  #|   } catch(err) {return undefined;}
  #| }

///|
extern "js" fn close_source(s : Source) -> Unit =
  #| s => require('node:fs').closeSync(s.fd)

///|
extern "js" fn strip_bom(s : String) -> String =
  #| s => s.replace(/^\uFEFF/,'')

///|
fn scan_file(
  path : String,
  planner : @p.StreamPlanner,
) -> Unit raise @p.PlanError {
  let s = open_source(path)
  if !is_open(s) {
    raise @p.Invalid("cannot open trace")
  }
  defer close_source(s)
  let mut first = true
  let mut line = 1L
  while true {
    guard batch(s) is Some(data) else {
      raise @p.Invalid(
        "read failure, invalid UTF-8 or long row near " + line.to_string(),
      )
    }
    if data == "" {
      break
    }
    let part = if first { strip_bom(data) } else { "time,tenant,key\n" + data }
    let rows = @p.parse_trace(part) catch {
      @p.Invalid(reason) =>
        raise @p.Invalid(
          "batch starting at " + line.to_string() + ": " + reason,
        )
    }
    if first {
      line += 1L
    }
    for row in rows {
      planner.add(row) catch {
        @p.Invalid(reason) =>
          raise @p.Invalid("row " + line.to_string() + ": " + reason)
      }
      line += 1L
    }
    first = false
  }
  if line <= 2L {
    raise @p.Invalid("empty trace")
  }
}

///|
extern "js" fn is_open(s : Source) -> Bool =
  #| s=>s!==undefined
