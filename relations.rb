# frozen_string_literal: true

require 'rexml/document'
require 'csv'

# Extracts CPP relationships and tracks discrepancies between inverse relations.
class RelationsExtractor
  attr_reader :relationships, :discrepancies, :relation_defs, :classification_mapper

  # Stores the relationships and discrepancies extracted from the CPPs.
  # @param relations_file [String] the path to the relations XML file
  # @param cpps_file [String] the path to the CPPs XML file
  def initialize(relations_file, cpps_file, classifications_file)
    @relation_defs = load_relation_defs(relations_file)
    @relationships = load_cpps(cpps_file)
    @classification_mapper = load_classification_mapper(classifications_file)
    @discrepancies = []
  end

  # Finds discrepancies between the relationships and their inverses.
  # @return [Array<Hash>] an array of discrepancy hashes
  def find_discrepancies
    @discrepancies = []
    @relationships.each do |cpp_id, cpp_info|
      cpp_info[:relations].each do |relation_id, related_cpp_ids|
        related_cpp_ids.each do |related_cpp_id|
          check_inverse_relationship(cpp_id, relation_id, related_cpp_id)
        end
      end
    end
    @discrepancies
  end

  # Return the relationships that are not marked as hidden in the relation definitions.
  # @return [Hash] a hash mapping CPP IDs to their visible relationships
  def visible_relationships
    result = {}
    @relationships.each do |cpp_id, cpp_info|
      visible_relations = cpp_info[:relations].reject { |relation_id, _| @relation_defs.dig(relation_id, :hidden) }
      result[cpp_id] = visible_relations
    end
    result
  end

  def cpps
    @relationships.values.map do |cpp_info|
      {
        id: cpp_info[:identifier],
        label: cpp_info[:identifier],
        sub: cpp_info[:title],
        logical_cluster: @classification_mapper[:logical][cpp_info[:classifications][:logical]],
        oais_cluster: @classification_mapper[:oais][cpp_info[:classifications][:oais]]
      }
    end
  end

  def cpp_links
    result = {}
    @relationships.each do |cpp_id, _|
      result[cpp_id] = "https://eosc-eden.github.io/wp1-cpp-descriptions/#{cpp_id.downcase}.html"
    end
    result
  end

  private

  # Loads the relation definitions from the given XML file.
  # @param relations_file [String] the path to the relations XML file
  # @return [Hash] a hash mapping relation identifiers to their definitions
  def load_relation_defs(relations_file)
    result = {}
    relations_xml = File.read(relations_file)
    relations_doc = REXML::Document.new(relations_xml)
    relations_doc.elements.each('//relation') do |relation|
      identifier = relation.attributes['identifier']
      node = relation.elements['node']&.text
      inverse_of = relation.elements['inverse_of']&.text
      generated = relation.attributes['generated'] == 'true'
      hidden = relation.attributes['hidden'] == 'true'

      result[identifier] = { node: node, inverse_of: inverse_of, generated: generated, hidden: hidden }
    end
    result
  end

  # Loads the CPPs and their relationships from the given XML file.
  # @param cpps_file [String] the path to the CPPs XML file
  # @return [Hash] a hash mapping CPP IDs to their extracted relationships
  def load_cpps(cpps_file)
    result = {}
    cpps_xml = File.read(cpps_file)
    cpps_doc = REXML::Document.new(cpps_xml)
    cpps_doc.elements.each('//cpp') do |cpp|
      cpp_id = cpp.attributes['identifier']
      result[cpp_id] = extract_cpp_info(cpp_id)
    end
    result
  end

  # Extracts the information for a given CPP from its XML file.
  # @param cpp_id [String] the ID of the CPP
  # @return [Hash] a hash containing the CPP's identifier, title, classifications, and relations
  def extract_cpp_info(cpp_id)
    result = {}
    cpp_file = File.join(File.dirname(__FILE__), cpp_id, "#{cpp_id.downcase}.xml")
    cpp_xml = File.read(cpp_file)
    cpp_doc = REXML::Document.new(cpp_xml)

    result[:identifier] = cpp_id
    result[:title] = REXML::XPath.first(cpp_doc, '//cpp:header/cpp:label')&.text
    result[:classifications] = {
      oais: REXML::XPath.first(cpp_doc, '//cpp:classification/cpp:oaisClassification')&.text,
      logical: REXML::XPath.first(cpp_doc, '//cpp:classification/cpp:logicalClassification')&.text
    }
    result[:relations] = extract_cpp_relations(cpp_id)

    result
  end

  # Extracts the relationships for a given CPP from its XML file.
  # @param cpp_id [String] the ID of the CPP
  # @return [Hash] a hash mapping relation identifiers to related CPP IDs
  def extract_cpp_relations(cpp_id)
    result = {}
    cpp_file = File.join(File.dirname(__FILE__), cpp_id, "#{cpp_id.downcase}.xml")
    cpp_xml = File.read(cpp_file)
    cpp_doc = REXML::Document.new(cpp_xml)

    @relation_defs.each do |relation_id, relation|
      related_cpp_ids = extract_related_cpp_ids(relation, cpp_doc)
      result[relation_id] = related_cpp_ids
    end

    result
  end

  # Loads the classification mapper from the given XML file.
  # @param classifications_file [String] the path to the classifications XML file
  # @return [Hash] a hash mapping classification identifiers to their cluster and label
  def load_classification_mapper(classifications_file)
    result = {}
    classifications_xml = File.read(classifications_file)
    classifications_doc = REXML::Document.new(classifications_xml)
    classifications_doc.elements.each('//classification') do |classification|
      identifier = classification.attributes['identifier']
      cluster = classification.attributes['cluster'].to_sym
      label = classification.elements['label']&.text
      result[cluster] ||= {}
      result[cluster][label] = identifier
    end
    result
  end

  # Extracts the related CPP IDs for a given relation from the CPP document.
  # @param relation [Hash] the relation definition
  # @param cpp_doc [REXML::Document] the parsed CPP XML document
  # @return [Array<String>] the list of related CPP IDs
  def extract_related_cpp_ids(relation, cpp_doc)
    node = relation[:node]
    related_cpp_ids = node ? REXML::XPath.match(cpp_doc, node).map(&:to_s) : []
    related_cpp_ids.sort.uniq
  end

  # Checks the inverse relationship for a given CPP and relation.
  # @param cpp_id [String] the ID of the CPP
  # @param relation_id [String] the ID of the relation
  # @param related_cpp_id [String] the ID of the related CPP
  # @return [void] reports discrepancies or generates inverse relationships as needed
  def check_inverse_relationship(cpp_id, relation_id, related_cpp_id)
    return unless relation_has_node?(relation_id)

    inverse_relation_id = @relation_defs.dig(relation_id, :inverse_of)
    return unless inverse_relation_id

    return if @relationships.dig(related_cpp_id, :relations, inverse_relation_id)&.include?(cpp_id)

    # If we reach here, it means the inverse relationship is missing and needs to be handled
    # Determine how to handle the missing inverse relationship based on its characteristics
    if inverse_relation_id == relation_id
      # the inverse relation is symmetrical, report discrepancy
      report_discrepancy(cpp_id, relation_id, related_cpp_id, inverse_relation_id, :symmetrical)
    elsif relation_has_node?(inverse_relation_id) && !@relation_defs.dig(inverse_relation_id, :generated)
      # the inverse relation has a node and should not be generated,
      # it should have been extracted from the related CPP, so report discrepancy
      report_discrepancy(cpp_id, relation_id, related_cpp_id, inverse_relation_id, :reciprocal)
    else
      # the inverse relation is not defined with a node or must be generated,
      unless generate_inverse_relationship(cpp_id, related_cpp_id, inverse_relation_id)
        report_discrepancy(cpp_id, relation_id, related_cpp_id, inverse_relation_id, :generated)
      end
    end
  end

  # Reports a discrepancy where an inverse relationship is expected but missing.
  # @param cpp_id [String] the ID of the CPP
  # @param relation_id [String] the ID of the relation
  # @param related_cpp_id [String] the ID of the related CPP
  # @param inverse_relation_id [String] the ID of the inverse relation
  # @param type [Symbol] the type of discrepancy (:symmetrical or :reciprocal)
  # @return [Array<Hash>] the updated list of discrepancies recorded
  def report_discrepancy(cpp_id, relation_id, related_cpp_id, inverse_relation_id, relation_type = :reciprocal)
    @discrepancies << {
      cpp_id: cpp_id, relation_id: relation_id, related_cpp_id: related_cpp_id,
      relation_type: relation_type, inverse_relation_id: inverse_relation_id
    }
  end

  # Generates the inverse relationship for a given CPP and relation.
  # @param cpp_id [String] the ID of the CPP
  # @param related_cpp_id [String] the ID of the related CPP
  # @param inverse_relation_id [String] the ID of the inverse relation
  # @return [Boolean] true if the inverse relationship was successfully added, false otherwise
  def generate_inverse_relationship(cpp_id, related_cpp_id, inverse_relation_id)
    @relationships[related_cpp_id] ||= {}
    @relationships[related_cpp_id][:relations] ||= {}

    @relationships[related_cpp_id][:relations][inverse_relation_id] ||= []
    @relationships[related_cpp_id][:relations][inverse_relation_id] << cpp_id unless cpp_id == related_cpp_id
    @relationships.dig(related_cpp_id, :relations, inverse_relation_id)&.include?(cpp_id)
  end

  # Checks if a relation has an associated node in the relation definitions.
  # @param relation_id [String] the ID of the relation
  # @return [Boolean] true if the relation has a node, false otherwise
  def relation_has_node?(relation_id)
    @relation_defs.dig(relation_id, :node)
  end
end

relations_file = File.join(File.dirname(__FILE__), 'relations.xml')
cpps_file = File.join(File.dirname(__FILE__), 'cpps.xml')
classifications_file = File.join(File.dirname(__FILE__), 'classifications.xml')

puts 'Initializing RelationsExtractor...'
puts "Relations file: #{relations_file}"
puts "CPPs file: #{cpps_file}"
puts "Classifications file: #{classifications_file}"

@extractor = RelationsExtractor.new(relations_file, cpps_file, classifications_file)

puts 'Finding discrepancies...'
@extractor.find_discrepancies
puts "Discrepancies found: #{@extractor.discrepancies.size}"

puts 'Writing discrepancies to relation_discrepancies.csv...'
CSV.open('relation_discrepancies.csv', 'w') do |file|
  file << ['CPP', 'Relation', 'Related CPP', 'Relation Type', 'Missing Inverse Relation']
  @extractor.discrepancies.each do |issue|
    file << [
      issue[:cpp_id],
      issue[:relation_id],
      issue[:related_cpp_id],
      issue[:relation_type],
      issue[:inverse_relation_id]
    ]
  end
end

puts 'Writing relationships to relations.json...'
require 'json'
File.write('relations.json', JSON.pretty_generate(@extractor.visible_relationships))

puts 'Writing CPP information to nodes.json...'
File.write('nodes.json', JSON.pretty_generate(@extractor.cpps))

puts "Writing list of CPP links to cpp-links.json..."
File.write('cpp-links.json', JSON.pretty_generate(@extractor.cpp_links))

puts 'Done.'
