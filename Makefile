# Primary target to build the PDF artifact
pdf: paper/softquery.pdf

clean:
	rm -rf paper/build
	rm -f paper/softquery.pdf

# Build recipe: ensure changes in sources (tex, bib, style) trigger rebuild
paper/softquery.pdf: paper/paper.tex paper/references.bib paper/arxiv.sty
	latexmk -cd -pdf -shell-escape -interaction=nonstopmode -halt-on-error -outdir=build paper/paper.tex
	mv paper/build/paper.pdf paper/softquery.pdf