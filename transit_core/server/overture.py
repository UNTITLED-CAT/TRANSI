"""Where the open data of Overture Maps lie. Every month has a release of its own, and the old
ones vanish after a while, so the newest is taken unless RELEASE names another one."""
import os

import pyarrow.fs as fs

BUCKET = "overturemaps-us-west-2/release/"


def store():
    proxy = os.environ.get("HTTPS_PROXY")
    return fs.S3FileSystem(anonymous=True, region="us-west-2", **({"proxy_options": proxy} if proxy else {}))


def release(s3):
    found = os.environ.get("RELEASE")
    return found or max(f.base_name for f in s3.get_file_info(fs.FileSelector(BUCKET)) if f.base_name[:2] == "20")
