@echo off
setlocal
rem Use the Developer Command Prompt supplied with the Visual Studio C++ tools.
pushd "%~dp0" || exit /b 1
set "main=Windows.cpp"
set "target=OnePublic"
set "subsystem=WINDOWS"
if /i "%~1"=="--test" (
    set "main=..\Tests\Windows.cpp"
    set "target=WindowsTests"
    set "subsystem=CONSOLE"
)
if not exist .build mkdir .build
rc /nologo /fo .build\Windows.res Windows.rc || (popd & exit /b 1)
cl /nologo /std:c++17 /EHsc /O2 /MT /utf-8 /W4 /DUNICODE /D_UNICODE /Fo.build\ /Fe.build\%target%.exe %main% One.cpp .build\Windows.res /link /Brepro /SUBSYSTEM:%subsystem% user32.lib gdi32.lib comctl32.lib comdlg32.lib shell32.lib ole32.lib oleaut32.lib uuid.lib
set result=%errorlevel%
popd
exit /b %result%
