%% portfolio-report.cls
%% The document class of every project report in the engineering portfolio (shux187/projects).
%% It follows the layout of a university computing project report: a title page; a declaration,
%% abstract and acknowledgment; contents and lists of figures and tables, numbered in roman; five
%% chapters, each headed "CHAPTER n" with its title in capitals and ending in a chapter summary, with
%% running headers; numbered references in IEEE style; and an appendix. The standard it implements
%% is docs/06-project-report-standard.md in the hub. Build with XeLaTeX, as Tectonic does.
\NeedsTeXFormat{LaTeX2e}
\ProvidesClass{portfolio-report}[2026/12/12 Engineering portfolio project report]

\LoadClass[a4paper,12pt,oneside]{report}

% ---------------------------------------------------------------------------------------------
% Engine, language and type: XeLaTeX with Latin Modern, the default fonts of LaTeX.
% ---------------------------------------------------------------------------------------------
\RequirePackage{iftex}
\RequireXeTeX
\RequirePackage{fontspec}
\RequirePackage[english]{babel}
\RequirePackage{csquotes}

% ---------------------------------------------------------------------------------------------
% Page: A4, margins of 25 mm, and one-and-a-half line spacing.
% ---------------------------------------------------------------------------------------------
\RequirePackage[a4paper,top=25mm,bottom=25mm,left=30mm,right=25mm,headheight=15pt]{geometry}
\RequirePackage{setspace}
\onehalfspacing
% Paragraphs start with an indent, with no space between them.
\setlength{\parskip}{0pt}
\setlength{\parindent}{1.5em}

% ---------------------------------------------------------------------------------------------
% Figures, tables, listings, diagrams and lists.
% ---------------------------------------------------------------------------------------------
\RequirePackage{graphicx}
\RequirePackage{xcolor}
\RequirePackage{array}
\RequirePackage{booktabs}
\RequirePackage{longtable}
\RequirePackage{tabularx}
\RequirePackage{multirow}
\RequirePackage{caption}
\captionsetup{skip=6pt}
\captionsetup[table]{position=top}
\RequirePackage{listings}
\RequirePackage{tikz}
\usetikzlibrary{arrows.meta,positioning,shapes.geometric,shapes.misc,fit,calc,backgrounds}
\RequirePackage{enumitem}
\setlist{itemsep=0.2em,topsep=0.3em}
\RequirePackage{amsmath}
\RequirePackage{cite}
\RequirePackage[nottoc]{tocbibind}
\RequirePackage[hidelinks]{hyperref}

% ---------------------------------------------------------------------------------------------
% The project's details, for the title page and the PDF's metadata.
% ---------------------------------------------------------------------------------------------
\newcommand{\@projectid}{}
\newcommand{\@projectbranch}{}
\newcommand{\@projectrepository}{shux187/projects}
\newcommand{\@projecttagline}{}
\newcommand{\projectid}[1]{\renewcommand{\@projectid}{#1}}
\newcommand{\projectbranch}[1]{\renewcommand{\@projectbranch}{#1}}
\newcommand{\projectrepository}[1]{\renewcommand{\@projectrepository}{#1}}
\newcommand{\projecttagline}[1]{\renewcommand{\@projecttagline}{#1}}

% The title page: the portfolio, the project's title and author, what the report is, and its date.
\renewcommand{\maketitle}{%
  % Numbered apart from the front matter, so no two pages share a page number in the PDF.
  \pagenumbering{alph}%
  \begin{titlepage}
    \centering
    \onehalfspacing
    {\Large\bfseries Engineering Portfolio\par}
    \vspace{0.4em}
    {\large \texttt{\@projectrepository}\par}
    \vspace{4em}
    {\LARGE\bfseries\@title\par}
    \ifx\@projecttagline\@empty\else
      \vspace{1em}
      {\large\itshape\@projecttagline\par}
    \fi
    \vspace{4em}
    {\large By\par}
    \vspace{0.6em}
    {\Large\bfseries\@author\par}
    \vfill
    {\normalsize A project report documenting the requirements, design, implementation and testing
      of project \@projectid{} of the engineering portfolio, on branch
      \texttt{\@projectbranch} of the repository \texttt{\@projectrepository}.\par}
    \vspace{3em}
    {\large\@date\par}
  \end{titlepage}
  \hypersetup{pdftitle={\@title},pdfauthor={\@author},pdfsubject={Project \@projectid}}%
}

% ---------------------------------------------------------------------------------------------
% Headings: chapters as "CHAPTER n" over the title in capitals, and unnumbered front matter in
% capitals too, both centred.
% ---------------------------------------------------------------------------------------------
\RequirePackage{titlesec}
\titleformat{\chapter}[display]
  {\normalfont\bfseries\centering}
  {\Large\MakeUppercase{\chaptertitlename}\ \thechapter}
  {0.6em}
  {\Large\MakeUppercase}
\titleformat{name=\chapter,numberless}[display]
  {\normalfont\bfseries\centering}
  {}
  {0pt}
  {\Large\MakeUppercase}
\titlespacing*{\chapter}{0pt}{3em}{2.5em}
\titleformat{\section}{\normalfont\Large\bfseries}{\thesection}{1em}{}
\titleformat{\subsection}{\normalfont\large\bfseries}{\thesubsection}{1em}{}
\titleformat{\subsubsection}{\normalfont\normalsize\bfseries}{\thesubsubsection}{1em}{}
\setcounter{secnumdepth}{3}
\setcounter{tocdepth}{2}

% babel sets these names as the document starts, so they're set through its English captions.
\addto\captionsenglish{%
  \renewcommand{\contentsname}{CONTENTS}%
  \renewcommand{\bibname}{REFERENCES}%
}

% ---------------------------------------------------------------------------------------------
% Running headers: the chapter's number and title in capitals at the head of each page, and the
% page number at its foot. Chapter openings and the front matter carry only the page number.
% ---------------------------------------------------------------------------------------------
\RequirePackage{fancyhdr}
\fancypagestyle{report}{%
  \fancyhf{}%
  \fancyhead[R]{\small\leftmark}%
  \fancyfoot[C]{\thepage}%
  \renewcommand{\headrulewidth}{0.4pt}%
}
\fancypagestyle{plain}{%
  \fancyhf{}%
  \fancyfoot[C]{\thepage}%
  \renewcommand{\headrulewidth}{0pt}%
}
\renewcommand{\chaptermark}[1]{\markboth{\MakeUppercase{\chaptername\ \thechapter.\ #1}}{}}

% \frontmatter starts the roman-numbered front matter; \mainmatter starts the chapters, numbered
% from 1, with running headers; \backmatter keeps the numbering for the references and appendix.
\newcommand{\frontmatter}{\clearpage\pagenumbering{roman}\pagestyle{plain}}
\newcommand{\mainmatter}{\clearpage\pagenumbering{arabic}\pagestyle{report}}
\newcommand{\backmatter}{\clearpage\pagestyle{report}}

% A front-matter section, such as DECLARATION, that's listed in the contents.
\newcommand{\frontsection}[1]{%
  \chapter*{#1}%
  \addcontentsline{toc}{chapter}{#1}%
  \markboth{\MakeUppercase{#1}}{}%
}

% The appendix: one unnumbered chapter, with its parts as unnumbered sections in the contents.
\newcommand{\appendixchapter}{%
  \clearpage
  \chapter*{APPENDIX}%
  \addcontentsline{toc}{chapter}{APPENDIX}%
  \markboth{APPENDIX}{}%
}
\newcommand{\appendixpart}[1]{%
  \section*{\MakeUppercase{#1}}%
  \addcontentsline{toc}{section}{#1}%
}

% ---------------------------------------------------------------------------------------------
% Tables the standard calls for: requirements, and test cases, each traced to the other.
% ---------------------------------------------------------------------------------------------
\newcolumntype{L}[1]{>{\raggedright\arraybackslash}p{#1}}
% \colwidth{f}: a column taking the fraction f of the line, less its padding, so that columns whose
% fractions add up to 1 fill the line exactly.
\newcommand{\colwidth}[1]{\dimexpr #1\linewidth-2\tabcolsep\relax}
% \begin{requirements}{Caption}{label} ... \end{requirements}: ID, requirement, MoSCoW priority,
% source, and the tests that check it.
\newenvironment{requirements}[2]{%
  \small
  \begin{longtable}{L{\colwidth{0.10}}L{\colwidth{0.44}}L{\colwidth{0.14}}L{\colwidth{0.14}}L{\colwidth{0.18}}}
    \caption{#1}\label{#2}\\
    \toprule
    \textbf{ID} & \textbf{Requirement} & \textbf{Priority} & \textbf{Source} & \textbf{Tests}\\
    \midrule
    \endfirsthead
    \toprule
    \textbf{ID} & \textbf{Requirement} & \textbf{Priority} & \textbf{Source} & \textbf{Tests}\\
    \midrule
    \endhead
    \bottomrule
    \endfoot
}{%
  \end{longtable}
}
% \begin{testcases}{Caption}{label} ... \end{testcases}: ID, what it checks, the requirements it
% traces to, and its result.
\newenvironment{testcases}[2]{%
  \small
  \begin{longtable}{L{\colwidth{0.11}}L{\colwidth{0.51}}L{\colwidth{0.20}}L{\colwidth{0.18}}}
    \caption{#1}\label{#2}\\
    \toprule
    \textbf{ID} & \textbf{What it checks} & \textbf{Requirements} & \textbf{Result}\\
    \midrule
    \endfirsthead
    \toprule
    \textbf{ID} & \textbf{What it checks} & \textbf{Requirements} & \textbf{Result}\\
    \midrule
    \endhead
    \bottomrule
    \endfoot
}{%
  \end{longtable}
}

% ---------------------------------------------------------------------------------------------
% Code listings, numbered by line, with the portfolio's languages defined.
% ---------------------------------------------------------------------------------------------
\definecolor{codecomment}{gray}{0.45}
\lstset{
  basicstyle=\ttfamily\footnotesize,
  keywordstyle=\bfseries,
  commentstyle=\color{codecomment}\itshape,
  numbers=left,
  numberstyle=\tiny,
  numbersep=6pt,
  frame=single,
  framesep=3pt,
  breaklines=true,
  breakatwhitespace=false,
  captionpos=t,
  showstringspaces=false,
  columns=fullflexible,
  keepspaces=true,
  tabsize=4,
  extendedchars=true,
  aboveskip=0.8em,
  belowskip=0.8em,
}
\renewcommand{\lstlistingname}{Listing}
\lstdefinelanguage{Solidity}{
  morekeywords={pragma,solidity,import,from,contract,interface,library,abstract,is,function,modifier,
    event,error,struct,enum,mapping,constructor,receive,fallback,returns,return,if,else,for,while,do,
    break,continue,emit,revert,require,assert,new,delete,try,catch,using,memory,storage,calldata,
    public,private,internal,external,pure,view,payable,constant,immutable,override,virtual,unchecked,
    assembly,address,bool,string,bytes,bytes2,bytes4,bytes10,bytes32,uint,uint8,uint16,uint32,uint64,
    uint80,uint96,uint128,uint256,int,int256,true,false,type,this,msg,block,tx},
  sensitive=true,
  morecomment=[l]{//},
  morecomment=[s]{/*}{*/},
  morestring=[b]",
}
\lstdefinelanguage{Go}{
  morekeywords={break,case,chan,const,continue,default,defer,else,fallthrough,for,func,go,goto,if,
    import,interface,map,package,range,return,select,struct,switch,type,var,nil,true,false,error,
    string,bool,byte,int,int64,uint32,uint64},
  sensitive=true,
  morecomment=[l]{//},
  morecomment=[s]{/*}{*/},
  morestring=[b]",
  morestring=[b]`,
}
\lstdefinelanguage{Rust}{
  morekeywords={as,async,await,break,const,continue,crate,else,enum,extern,false,fn,for,if,impl,in,let,
    loop,match,mod,move,mut,pub,ref,return,self,Self,static,struct,super,trait,true,type,unsafe,use,
    where,while,dyn},
  sensitive=true,
  morecomment=[l]{//},
  morecomment=[s]{/*}{*/},
  morestring=[b]",
}
\lstdefinelanguage{TypeScript}{
  morekeywords={abstract,as,async,await,break,case,catch,class,const,continue,default,delete,do,else,
    enum,export,extends,false,finally,for,from,function,if,implements,import,in,instanceof,interface,
    let,new,null,of,private,protected,public,readonly,return,static,super,switch,this,throw,true,try,
    type,typeof,undefined,var,void,while,yield},
  sensitive=true,
  morecomment=[l]{//},
  morecomment=[s]{/*}{*/},
  morestring=[b]",
  morestring=[b]',
  morestring=[b]`,
}

% ---------------------------------------------------------------------------------------------
% Diagrams: the styles the reports' TikZ figures share.
% ---------------------------------------------------------------------------------------------
\tikzset{
  box/.style={draw,rounded corners=2pt,align=center,minimum height=2.2em,inner sep=5pt,font=\small},
  actor/.style={draw,ellipse,align=center,minimum height=2.2em,inner sep=4pt,font=\small},
  store/.style={draw,shape=rectangle,align=center,minimum height=2em,inner sep=4pt,font=\small,
    double,double distance=1pt},
  state/.style={draw,rounded corners=8pt,align=center,minimum height=2.2em,inner sep=5pt,font=\small},
  flow/.style={-{Stealth[length=2.5mm]},thin},
  label/.style={font=\footnotesize,align=center,fill=white,inner sep=1pt},
}

\endinput
